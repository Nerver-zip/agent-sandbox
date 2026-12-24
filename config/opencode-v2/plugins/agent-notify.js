import { Plugin } from "@opencode/plugin";

export default Plugin.define({
  id: "agent-notify",
  setup(ctx) {
    const controller = new AbortController();
    const lastNotified = new Map();

    const notify = async (sessionID) => {
      const now = Date.now();
      if (now - (lastNotified.get(sessionID) ?? 0) < 3000) return;
      lastNotified.set(sessionID, now);

      let cwd = ctx.location.directory;
      let message = "";
      try {
        const session = await ctx.session.get({ sessionID });
        cwd = session.directory ?? cwd;
        message = session.title ?? "";
      } catch (_) {
        // Session details are optional; still notify with the plugin location.
      }

      try {
        const proc = Bun.spawn(["agent-notify", "opencode"], {
          stdin: new Blob([JSON.stringify({ cwd, last_assistant_message: message })]),
          stdout: "ignore",
          stderr: "ignore",
        });
        await proc.exited;
      } catch (_) {
        // Notifications must never interrupt the session.
      }
    };

    void (async () => {
      try {
        for await (const event of ctx.event.subscribe({
          types: ["session.idle"],
          signal: controller.signal,
        })) {
          await notify(event.properties?.sessionID ?? "unknown");
        }
      } catch (error) {
        if (!controller.signal.aborted) console.error("OpenCode notification plugin failed", error);
      }
    })();

    return () => controller.abort();
  },
});
