import { serve } from 'https://deno.land/std@0.168.0/http/server.ts';
import type { SupabaseClient, User } from 'npm:@supabase/supabase-js@2';
import {
  corsHeaders,
  requireAuth,
  jsonResponse,
  handleError,
  AuthError,
} from '../_shared/auth.ts';

const ADMIN_ROLES = ['admin', 'superadmin'];
const STAFF_ADMIN_ROLES = ['admin', 'superadmin', 'principal', 'registrar'];
const ALLOWED_TARGET_ROLES = [
  'admin',
  'superadmin',
  'principal',
  'registrar',
  'teacher',
  'student',
  'parent',
];
const EMAIL_REGEX = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

async function sha256Hex(text: string): Promise<string> {
  const data = new TextEncoder().encode(text);
  const hashBuffer = await crypto.subtle.digest('SHA-256', data);
  return Array.from(new Uint8Array(hashBuffer))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('');
}

async function findAuthUserByEmail(
  adminClient: SupabaseClient,
  email: string,
): Promise<User | null> {
  const target = email.trim().toLowerCase();
  const perPage = 200;
  let page = 1;

  while (true) {
    const { data, error } = await adminClient.auth.admin.listUsers({ page, perPage });
    if (error) {
      throw new AuthError(500, `Failed to look up auth users: ${error.message}`);
    }
    const users = data?.users ?? [];
    const found = users.find((u) => u.email?.toLowerCase() === target);
    if (found) return found;
    if (users.length < perPage) return null;
    page++;
  }
}

serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  try {
    const caller = await requireAuth(req, [
      'teacher',
      'admin',
      'superadmin',
      'principal',
      'registrar',
    ]);

    const body = await req.json();
    const action = typeof body?.action === 'string' ? body.action : '';

    if (action === 'create_user') {
      const rawEmail = typeof body?.email === 'string' ? body.email.trim() : '';
      const password = typeof body?.password === 'string' ? body.password : '';
      const targetRole = typeof body?.role === 'string' ? body.role.trim().toLowerCase() : '';
      const mustChangePassword = body?.mustChangePassword !== false;
      const conflictOnExisting = body?.conflictOnExisting === true;

      if (!EMAIL_REGEX.test(rawEmail)) {
        throw new AuthError(400, 'Invalid email address.');
      }
      if (!ALLOWED_TARGET_ROLES.includes(targetRole)) {
        throw new AuthError(400, 'Invalid target role.');
      }

      const isTargetStaffAdmin = STAFF_ADMIN_ROLES.includes(targetRole);
      const minPasswordLength = isTargetStaffAdmin ? 8 : 6;
      if (password.length < minPasswordLength) {
        throw new AuthError(
          400,
          `Password must be at least ${minPasswordLength} characters.`,
        );
      }

      // Enforce creation role matrix
      if (isTargetStaffAdmin && !ADMIN_ROLES.includes(caller.role)) {
        throw new AuthError(403, 'Forbidden: Only Super Admins can create staff/admin accounts.');
      }
      if (targetRole === 'teacher' && !STAFF_ADMIN_ROLES.includes(caller.role)) {
        throw new AuthError(403, 'Forbidden: Only Admins/Registrars/Principals can create teacher accounts.');
      }

      const existingAuthUser = await findAuthUserByEmail(caller.adminClient, rawEmail);
      if (existingAuthUser) {
        if (conflictOnExisting) {
          throw new AuthError(409, 'An account with this email already exists.');
        }
      } else {
        const { error: createError } = await caller.adminClient.auth.admin.createUser({
          email: rawEmail,
          password,
          email_confirm: true,
          user_metadata: {
            role: targetRole,
            must_change_password: mustChangePassword,
          },
        });
        if (createError) {
          const msg = createError.message ?? 'Failed to create auth user.';
          if (msg.toLowerCase().includes('already') && !conflictOnExisting) {
            // Non-fatal when duplicate is allowed
          } else {
            throw new AuthError(400, msg);
          }
        }
      }

      const { data: existingRow } = await caller.adminClient
        .from('users')
        .select('id')
        .ilike('username', rawEmail)
        .limit(1)
        .maybeSingle();

      if (existingRow) {
        if (conflictOnExisting) {
          throw new AuthError(409, 'An account with this email already exists.');
        }
      } else {
        const passwordHash = await sha256Hex(password);
        const { error: insertError } = await caller.adminClient.from('users').insert({
          username: rawEmail,
          password: passwordHash,
          role: targetRole,
        });
        if (insertError) {
          throw new AuthError(500, `Failed to create database record: ${insertError.message}`);
        }
      }

      return jsonResponse({ success: true }, 200);
    }

    if (action === 'reset_password') {
      if (!STAFF_ADMIN_ROLES.includes(caller.role)) {
        throw new AuthError(403, 'Forbidden: Insufficient permissions to reset passwords.');
      }

      const rawEmail = typeof body?.email === 'string' ? body.email.trim() : '';
      const newPassword = typeof body?.newPassword === 'string' ? body.newPassword : '';

      if (!EMAIL_REGEX.test(rawEmail)) {
        throw new AuthError(400, 'Invalid email address.');
      }
      if (newPassword.length < 6) {
        throw new AuthError(400, 'New password must be at least 6 characters.');
      }

      const { data: targetRow } = await caller.adminClient
        .from('users')
        .select('role')
        .ilike('username', rawEmail)
        .limit(1)
        .maybeSingle();

      const targetRole = (targetRow?.role ?? 'student').toString().toLowerCase();
      if (STAFF_ADMIN_ROLES.includes(targetRole) && !ADMIN_ROLES.includes(caller.role)) {
        throw new AuthError(403, 'Forbidden: Only Super Admins can reset staff/admin passwords.');
      }

      const authUser = await findAuthUserByEmail(caller.adminClient, rawEmail);
      if (authUser) {
        const { error: updateError } = await caller.adminClient.auth.admin.updateUserById(
          authUser.id,
          {
            password: newPassword,
            email_confirm: true,
            user_metadata: {
              ...(authUser.user_metadata ?? {}),
              must_change_password: true,
            },
          },
        );
        if (updateError) {
          throw new AuthError(500, `Failed to reset auth password: ${updateError.message}`);
        }
      } else {
        const { error: createError } = await caller.adminClient.auth.admin.createUser({
          email: rawEmail,
          password: newPassword,
          email_confirm: true,
          user_metadata: {
            role: targetRole,
            must_change_password: true,
          },
        });
        if (createError) {
          throw new AuthError(500, `Failed to provision auth user: ${createError.message}`);
        }
      }

      const passwordHash = await sha256Hex(newPassword);
      const { error: dbUpdateError } = await caller.adminClient
        .from('users')
        .update({ password: passwordHash })
        .ilike('username', rawEmail);

      if (dbUpdateError) {
        throw new AuthError(500, `Failed to update user password hash: ${dbUpdateError.message}`);
      }

      return jsonResponse({ success: true }, 200);
    }

    if (action === 'delete_user') {
      if (!ADMIN_ROLES.includes(caller.role)) {
        throw new AuthError(403, 'Forbidden: Only Super Admins can delete user accounts.');
      }

      const rawEmail = typeof body?.email === 'string' ? body.email.trim() : '';
      if (!rawEmail) {
        throw new AuthError(400, 'Email is required.');
      }
      if (rawEmail.toLowerCase() === caller.email.toLowerCase()) {
        throw new AuthError(400, 'Cannot delete your own account.');
      }

      const authUser = await findAuthUserByEmail(caller.adminClient, rawEmail);
      if (authUser) {
        const { error: deleteAuthError } = await caller.adminClient.auth.admin.deleteUser(
          authUser.id,
        );
        if (deleteAuthError) {
          throw new AuthError(500, `Failed to delete auth user: ${deleteAuthError.message}`);
        }
      }

      const { error: dbDeleteError } = await caller.adminClient
        .from('users')
        .delete()
        .ilike('username', rawEmail);

      if (dbDeleteError) {
        throw new AuthError(500, `Failed to delete user record: ${dbDeleteError.message}`);
      }

      return jsonResponse({ success: true }, 200);
    }

    throw new AuthError(400, `Unknown action: ${action}`);
  } catch (error) {
    return handleError(error, 400);
  }
});
