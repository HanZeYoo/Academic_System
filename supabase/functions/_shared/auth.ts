import { createClient, SupabaseClient, User } from 'npm:@supabase/supabase-js@2';

export const corsHeaders: Record<string, string> = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

export class AuthError extends Error {
  status: number;
  constructor(status: number, message: string) {
    super(message);
    this.name = 'AuthError';
    this.status = status;
  }
}

export interface AuthenticatedCaller {
  user: User;
  email: string;
  role: string;
  adminClient: SupabaseClient;
}

export function createAdminClient(): SupabaseClient {
  const supabaseUrl = Deno.env.get('SUPABASE_URL');
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');

  if (!supabaseUrl || !serviceRoleKey) {
    throw new AuthError(500, 'Server configuration error: missing Supabase credentials.');
  }

  return createClient(supabaseUrl, serviceRoleKey, {
    auth: {
      autoRefreshToken: false,
      persistSession: false,
    },
  });
}

export async function requireAuth(
  req: Request,
  allowedRoles?: string[],
): Promise<AuthenticatedCaller> {
  const authHeader = req.headers.get('Authorization') ?? req.headers.get('authorization');
  if (!authHeader || !authHeader.startsWith('Bearer ')) {
    throw new AuthError(401, 'Unauthorized: Missing Bearer token.');
  }

  const token = authHeader.slice('Bearer '.length).trim();
  if (!token) {
    throw new AuthError(401, 'Unauthorized: Empty Bearer token.');
  }

  const adminClient = createAdminClient();
  const { data, error } = await adminClient.auth.getUser(token);

  if (error || !data?.user?.email) {
    throw new AuthError(401, 'Unauthorized: Invalid or expired session.');
  }

  const email = data.user.email;

  const { data: userRow, error: roleError } = await adminClient
    .from('users')
    .select('role, username')
    .ilike('username', email)
    .limit(1)
    .maybeSingle();

  if (roleError) {
    throw new AuthError(500, 'Failed to verify user role.');
  }

  const role = (userRow?.role ?? '').toString().toLowerCase();

  if (allowedRoles && !allowedRoles.includes(role)) {
    throw new AuthError(403, 'Forbidden: Insufficient permissions.');
  }

  return {
    user: data.user,
    email,
    role,
    adminClient,
  };
}

export function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    status,
  });
}

export function handleError(error: unknown, defaultStatus = 400): Response {
  if (error instanceof AuthError) {
    return jsonResponse({ error: error.message }, error.status);
  }
  const message = error instanceof Error ? error.message : String(error ?? 'Unknown error');
  console.error('Edge Function error:', message);
  return jsonResponse({ error: message }, defaultStatus);
}
