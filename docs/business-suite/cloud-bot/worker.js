// Optional Cloud Business Bot receiver (owner-deployed, off by default).
// Secrets via environment: BOT_TOKEN, WEBHOOK_SECRET. Never commit values.
// Verifies Telegram secret header, dedupes update_id in memory (use KV/D1
// in production), evaluates simple keyword rules, manual takeover via
// TAKEOVER_CHATS env list. No native session is uploaded.
const seen = new Set();
export default {
  async fetch(request, env) {
    if (request.method !== "POST") return new Response("ok");
    if (request.headers.get("x-telegram-bot-api-secret-token") !== env.WEBHOOK_SECRET) {
      return new Response("forbidden", { status: 403 });
    }
    const update = await request.json().catch(() => null);
    if (!update || seen.has(update.update_id)) return new Response("ok");
    seen.add(update.update_id);
    if (seen.size > 10000) seen.clear();
    if (update.business_connection) {
      // Record connection state in KV/D1 in production; never auto-reply
      // until owner enables the connection scope explicitly.
      return new Response("ok");
    }
    const message = update.business_message || update.message;
    if (!message || !message.text || message.from?.is_bot) return new Response("ok");
    const takeover = (env.TAKEOVER_CHATS || "").split(",").filter(Boolean);
    if (takeover.includes(String(message.chat.id))) return new Response("ok");
    const rules = JSON.parse(env.RULES_JSON || "[]");
    const text = message.text.toLowerCase();
    for (const rule of rules) {
      if (rule.keyword && text.includes(rule.keyword.toLowerCase()) && rule.reply) {
        await fetch(`https://api.telegram.org/bot${env.BOT_TOKEN}/sendMessage`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ chat_id: message.chat.id, text: rule.reply })
        });
        break;
      }
    }
    return new Response("ok");
  }
};
