import { serve } from 'https://deno.land/std@0.168.0/http/server.ts';
import nodemailer from 'npm:nodemailer@6.10.0';
import { corsHeaders, requireAuth, jsonResponse, handleError } from '../_shared/auth.ts';

function escapeHtml(text: string): string {
  return text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');
}

function sanitizeMessageToHtml(raw: string): string {
  // Escape everything first, then restore only safe inline formatting tags.
  let safe = escapeHtml(raw);
  safe = safe
    .replaceAll('&lt;b&gt;', '<b>')
    .replaceAll('&lt;/b&gt;', '</b>')
    .replaceAll('&lt;strong&gt;', '<strong>')
    .replaceAll('&lt;/strong&gt;', '</strong>')
    .replaceAll('&lt;i&gt;', '<i>')
    .replaceAll('&lt;/i&gt;', '</i>')
    .replaceAll('&lt;br&gt;', '<br>')
    .replaceAll('&lt;br/&gt;', '<br/>')
    .replaceAll('&lt;br /&gt;', '<br/>');
  return safe.replaceAll('\n', '<br>');
}

function buildHtmlContent(subject: string, messageText: string): string {
  const safeSubject = escapeHtml(subject);
  const safeBody = sanitizeMessageToHtml(messageText);
  const year = new Date().getFullYear();

  return `<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <style>
    body {
      font-family: 'Segoe UI', Tahoma, Geneva, Verdana, sans-serif;
      background-color: #f4f7f6;
      margin: 0;
      padding: 0;
    }
    .container {
      max-width: 600px;
      margin: 40px auto;
      background-color: #ffffff;
      border-radius: 8px;
      overflow: hidden;
      box-shadow: 0 4px 15px rgba(0,0,0,0.05);
      border: 1px solid #eaeaea;
    }
    .header {
      background-color: #2B81B7;
      color: #ffffff;
      padding: 24px;
      text-align: center;
    }
    .header h2 {
      margin: 0;
      font-size: 20px;
      font-weight: 600;
      letter-spacing: 0.5px;
    }
    .content {
      padding: 32px 24px;
      color: #333333;
      line-height: 1.6;
      font-size: 15px;
    }
    .content p {
      margin-bottom: 20px;
    }
    .footer {
      background-color: #fafafa;
      padding: 16px 24px;
      text-align: center;
      color: #888888;
      font-size: 12px;
      border-top: 1px solid #eeeeee;
    }
  </style>
</head>
<body>
  <div class="container">
    <div class="header">
      <h2>NotifyED Academic System</h2>
    </div>
    <div class="content">
      <h3 style="color: #0F2B48; margin-top: 0;">${safeSubject}</h3>
      <p>${safeBody}</p>
      <br>
      <p>Best regards,<br><strong>NotifyED Academic System Team</strong></p>
    </div>
    <div class="footer">
      <p>This is an automated message. Please do not reply directly to this email.</p>
      <p>&copy; ${year} NotifyED Academic System. All rights reserved.</p>
    </div>
  </div>
</body>
</html>`;
}

const EMAIL_REGEX = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  try {
    await requireAuth(req, ['teacher', 'admin', 'superadmin', 'principal', 'registrar']);

    const { toEmail, subject, messageText } = await req.json();

    if (typeof toEmail !== 'string' || !EMAIL_REGEX.test(toEmail.trim())) {
      return jsonResponse({ error: 'Invalid recipient email address.' }, 400);
    }
    if (typeof subject !== 'string' || !subject.trim()) {
      return jsonResponse({ error: 'Email subject is required.' }, 400);
    }
    if (typeof messageText !== 'string' || !messageText.trim()) {
      return jsonResponse({ error: 'Email message is required.' }, 400);
    }

    const recipient = toEmail.trim();
    const cleanSubject = subject.trim();
    const html = buildHtmlContent(cleanSubject, messageText);

    const resendApiKey = Deno.env.get('RESEND_API_KEY');
    if (resendApiKey) {
      const fromAddress = Deno.env.get('EMAIL_FROM') ?? 'NotifyED <onboarding@resend.dev>';
      const res = await fetch('https://api.resend.com/emails', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${resendApiKey}`,
        },
        signal: AbortSignal.timeout(15000),
        body: JSON.stringify({
          from: fromAddress,
          to: [recipient],
          subject: cleanSubject,
          html,
        }),
      });

      const resData = await res.json().catch(() => ({}));
      if (!res.ok) {
        console.error('Resend API error:', res.status, resData);
        return jsonResponse({ error: `Email API error (${res.status}).` }, 502);
      }

      return jsonResponse({ success: true, provider: 'resend', data: resData }, 200);
    }

    const smtpEmail = Deno.env.get('SMTP_EMAIL');
    const smtpAppPassword = Deno.env.get('SMTP_APP_PASSWORD');

    if (smtpEmail && smtpAppPassword) {
      const transporter = nodemailer.createTransport({
        host: 'smtp.gmail.com',
        port: 465,
        secure: true,
        auth: {
          user: smtpEmail,
          pass: smtpAppPassword,
        },
        connectionTimeout: 10000,
        greetingTimeout: 10000,
        socketTimeout: 15000,
      });

      const info = await transporter.sendMail({
        from: `"NotifyED Academic System" <${smtpEmail}>`,
        to: recipient,
        subject: cleanSubject,
        html,
      });

      return jsonResponse({ success: true, provider: 'smtp', messageId: info.messageId }, 200);
    }

    return jsonResponse(
      { error: 'Email service is not configured. Set RESEND_API_KEY or SMTP_EMAIL/SMTP_APP_PASSWORD.' },
      500,
    );
  } catch (error) {
    return handleError(error, 500);
  }
});
