import webpush from "npm:web-push";
import { createClient } from "npm:@supabase/supabase-js";
const cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-push-webhook-secret", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const json = (body, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async request => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return json({ error: "Method not allowed." }, 405);
  try {
    const requestBody = await request.json();
    const body = requestBody && typeof requestBody === "object" ? requestBody : {};
    const secret = Deno.env.get("PUSH_WEBHOOK_SECRET");
    const isWebhook = !!secret && request.headers.get("x-push-webhook-secret") === secret;
    const isTest = !isWebhook && body.action === "test";
    if (!isWebhook && !isTest) return json({ error: "Unauthorized" }, 401);
    let record = isWebhook ? body.record : null;
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!supabaseUrl || !serviceRoleKey) return json({ error: "Push service is not configured." }, 500);
    const admin = createClient(supabaseUrl, serviceRoleKey);
    if (isTest) {
      const token = request.headers.get("Authorization")?.match(/^Bearer\s+(.+)$/i)?.[1];
      if (!token) return json({ error: "Sign in before sending a test notification." }, 401);
      const { data, error: authError } = await admin.auth.getUser(token);
      if (authError || !data?.user) return json({ error: "The signed-in user could not be verified." }, 401);
      record = {
        id: `test-${crypto.randomUUID()}`,
        user_id: data.user.id,
        type: "system",
        message: "This is a test push notification from Boopa.",
      };
    }
    if (!record?.user_id) return json({ error: "Notification record is incomplete." }, 400);
    const publicKey = Deno.env.get("VAPID_PUBLIC_KEY");
    const privateKey = Deno.env.get("VAPID_PRIVATE_KEY");
    if (!publicKey || !privateKey) return json({ error: "Push service is not configured." }, 500);
    webpush.setVapidDetails(Deno.env.get("VAPID_SUBJECT") || "mailto:admin@boopa.app", publicKey, privateKey);
    if (record.type === "message" && record.actor_id) {
      const cutoff = new Date(Date.now() - 60 * 1000).toISOString();
      const { data: activePresence, error: presenceError } = await admin
        .from("active_chat_presence")
        .select("user_id")
        .eq("user_id", record.user_id)
        .eq("chat_user_id", record.actor_id)
        .gte("updated_at", cutoff)
        .maybeSingle();
      if (presenceError) throw presenceError;
      if (activePresence) return json({ sent: 0, suppressed: 1, reason: "active_conversation" });
    }
    const { data: subscriptions, error } = await admin.from("push_subscriptions").select("id,endpoint,p256dh,auth").eq("user_id", record.user_id);
    if (error) throw error;
    const senderResult = record.actor_id ? await admin.from("profiles").select("full_name").eq("id", record.actor_id).maybeSingle() : { data: null };
    const senderName = senderResult.data?.full_name || "Someone";
    const allowedTypes = new Set(["message", "friend_request", "friend_request_accepted", "community", "opportunity", "system"]);
    const type = allowedTypes.has(record.type) ? record.type : "system";
    const eventCopy = {
      message: { title: "New message", body: `${senderName} sent you a message.` },
      friend_request: { title: "New connection request", body: `${senderName} wants to connect with you on Boopa.` },
      friend_request_accepted: { title: "Connection accepted", body: `${senderName} accepted your connection request.` },
    };
    const fallbackCopy = { title: "Boopa", body: record.message || "You have a new Boopa notification." };
    const copy = eventCopy[type] || fallbackCopy;
    const url = type === "message" && record.actor_id
      ? `/?open=messages&user_id=${encodeURIComponent(record.actor_id)}`
      : type === "friend_request_accepted" && record.actor_id
        ? `/?open=profile&user_id=${encodeURIComponent(record.actor_id)}`
        : "/?open=notifications";
    const notification = {
      type,
      title: copy.title,
      body: copy.body,
      url,
      icon: "/boopa-icon-192.png",
      badge: "/boopa-icon-192.png",
      tag: `boopa-${record.id || `${type}-${record.user_id}`}`,
      notificationId: record.id || null,
      senderId: record.actor_id || null,
      test: isTest,
      data: { senderId: record.actor_id || null, notificationId: record.id || null },
    };
    const deliveries = await Promise.all((subscriptions || []).map(async subscription => {
      try {
        await webpush.sendNotification(
          { endpoint: subscription.endpoint, keys: { p256dh: subscription.p256dh, auth: subscription.auth } },
          JSON.stringify(notification),
          { TTL: 60 * 60, urgency: "high" },
        );
        return { ok: true };
      } catch (error) {
        if (error.statusCode === 404 || error.statusCode === 410) {
          const { error: deleteError } = await admin.from("push_subscriptions").delete().eq("id", subscription.id);
          if (deleteError) throw deleteError;
          return { ok: false, expired: true };
        }
        console.error("PUSH_DELIVERY_FAILED", error.message || "unknown error");
        return { ok: false, expired: false };
      }
    }));
    const failed = deliveries.filter(delivery => !delivery.ok && !delivery.expired).length;
    if (failed) return json({ error: "One or more phone notifications could not be delivered.", sent: deliveries.filter(delivery => delivery.ok).length, failed }, 502);
    const sent = deliveries.filter(delivery => delivery.ok).length;
    if (isTest && !sent) return json({ error: "No active push subscriptions were found for this account.", sent: 0 }, 409);
    return json({ sent, removed: deliveries.filter(delivery => delivery.expired).length });
  } catch (error) { console.error("PUSH_NOTIFICATION_FAILED", error.message || "unknown error"); return json({ error: "Push notification delivery failed." }, 500); }
});
