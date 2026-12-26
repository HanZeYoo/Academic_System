import { serve } from "https://deno.land/std@0.168.0/http/server.ts"
import { JWT } from 'npm:google-auth-library@9'
import { corsHeaders, requireAuth, jsonResponse, handleError } from '../_shared/auth.ts'

serve(async (req) => {
  // Handle CORS preflight requests
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }

  try {
    await requireAuth(req, ['teacher', 'admin', 'superadmin', 'principal', 'registrar'])

    const { title, body, token, data } = await req.json()

    if (!token || typeof token !== 'string' || !token.trim()) {
      throw new Error('No FCM token provided')
    }
    if (!title || typeof title !== 'string' || !title.trim()) {
      throw new Error('Notification title is required')
    }
    if (!body || typeof body !== 'string' || !body.trim()) {
      throw new Error('Notification body is required')
    }

    // Get the service account from Supabase secrets
    const serviceAccountStr = Deno.env.get('FIREBASE_SERVICE_ACCOUNT')
    if (!serviceAccountStr) {
      throw new Error('FIREBASE_SERVICE_ACCOUNT secret is missing')
    }

    const serviceAccount = JSON.parse(serviceAccountStr)

    // Authenticate and get an OAuth 2.0 token
    const jwtClient = new JWT({
      email: serviceAccount.client_email,
      key: serviceAccount.private_key,
      scopes: ['https://www.googleapis.com/auth/firebase.messaging'],
    })

    const authTokens = await jwtClient.getAccessToken()
    const accessToken = authTokens.token

    if (!accessToken) {
      throw new Error('Failed to get access token')
    }

    // Send the push notification
    const fcmPayload = {
      message: {
        token: token,
        notification: {
          title: title,
          body: body,
        },
        data: data || {},
      },
    }

    const projectId = serviceAccount.project_id
    const response = await fetch(
      `https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`,
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${accessToken}`,
        },
        body: JSON.stringify(fcmPayload),
      }
    )

    const responseData = await response.json()

    if (!response.ok) {
      console.error('FCM API Error:', responseData)
      throw new Error(`FCM API Error: ${JSON.stringify(responseData)}`)
    }

    return jsonResponse({ success: true, data: responseData }, 200)
  } catch (error) {
    return handleError(error, 400)
  }
})
