<script lang="ts">
  import { tick } from "svelte";
  import Icon from "../components/Icon.svelte";
  import Markdown from "../components/Markdown.svelte";
  import { copyText } from "../lib/clipboard";
  import type { App } from "../lib/app.svelte";
  import { t } from "../lib/i18n/i18n";

  let { app }: { app: App } = $props();
  const mac = $derived(app.mac);
  const visibleMessages = $derived(mac.messages.filter(m => m.content.trim() || m.streaming || m.toolCalls?.length));
  const populated = $derived(!!visibleMessages.length || mac.turn.active || mac.loading);
  const canSend = $derived(mac.writable && (mac.selected || mac.canCreate) && !!mac.draft.trim() && !mac.loading && !mac.busy);
  let transcript = $state<HTMLElement>();
  let follow = $state(true);
  let input = $state<HTMLTextAreaElement>();
  function bottom() { if (transcript) transcript.scrollTop = transcript.scrollHeight; follow = true; }
  $effect(() => {
    mac.selected;
    void tick().then(bottom);
  });
  $effect(() => {
    mac.messages;
    mac.turn;
    if (follow) void tick().then(() => { if (follow) bottom(); });
  });
  $effect(() => {
    mac.draft;
    if (input) { input.style.height = "auto"; input.style.height = Math.min(180, Math.max(36, input.scrollHeight)) + "px"; }
  });
  function send() { if (canSend && !mac.turn.active) { follow = true; void mac.work(() => mac.send()); } }
</script>

<section class="chat-screen live-chat" class:has-messages={populated} aria-label={t("Chat")}>
  {#if !mac.client}
    <button class="chip" onclick={() => app.go("mac")}>{t("Connect")}</button>
  {:else}
    <div class="wordmark" role="img" aria-label="MLX-Serve" hidden={populated}></div>
    <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
    <div id="transcript" class="transcript" tabindex="0" aria-label={t("Conversation")} hidden={!populated} bind:this={transcript} onscroll={() => {
      if (transcript) follow = transcript.scrollHeight - transcript.clientHeight - transcript.scrollTop < 45;
    }}>
      {#each visibleMessages as m (m.id)}
        <article class="message {m.role === "user" ? "user" : "assistant"}">
          <div class="message-body">
            {#if m.content.trim()}
              <div class="message-text" class:markdown={m.role === "assistant"}>
                {#if m.role === "assistant"}<Markdown source={m.content} />{:else}{m.content}{/if}
              </div>
            {/if}
            {#each m.toolCalls ?? [] as call, i (i)}
              {@const running = mac.turn.active && call.running && call.result === undefined}
              <details class="tool-card native-tool" class:running>
                <summary>
                  <Icon name="wrench" />
                  <code>{call.name}</code>
                  <span>{call.result !== undefined ? t("Tool result") : running ? t("Running…") : t("No result recorded")}</span>
                  <span class="tool-chevron">›</span>
                </summary>
                <div class="tool-call-body">
                  <section class="tool-result">
                    <strong>{t("Tool arguments")}</strong>
                    <pre>{call.arguments}</pre>
                    {#if call.argumentsTruncated}<p>{t("Tool preview shortened; see the Mac for the full text.")}</p>{/if}
                  </section>
                  {#if call.result !== undefined}
                    <section class="tool-result">
                      <strong>{t("Tool result")}</strong>
                      <pre>{call.result}</pre>
                      {#if call.resultTruncated}<p>{t("Tool preview shortened; see the Mac for the full text.")}</p>{/if}
                    </section>
                  {/if}
                </div>
              </details>
            {/each}
            {#if m.streaming && !m.content && !m.toolCalls?.length}<span class="stream-wait">{t("Thinking…")}</span>{/if}
          </div>
          <footer>
            {#if m.timestamp && Number.isFinite(Date.parse(m.timestamp))}<time datetime={m.timestamp}>{new Date(m.timestamp).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" })}</time>{/if}
            {#if m.content.trim()}<button title={t("Copy Message")} aria-label={t("Copy Message")} onclick={async () => { if (!await copyText(m.content)) mac.error = t("Clipboard unavailable. Select the text and copy it manually."); }}><Icon name="copy" /></button>{/if}
          </footer>
        </article>
      {/each}
      {#if mac.loading}<p>{t("Loading")}</p>{/if}
      {#if mac.turn.approvalPending && !mac.turn.approvals.length}<p>{t("A tool is waiting for approval on the Mac.")}</p>{/if}
      {#each mac.turn.approvals as pending (pending.id)}
        <section class="mac-approval">
          <h2>{t("Approve native tool")}: {pending.tool}</h2>
          <pre>{pending.arguments}</pre>
          {#if !pending.canApprove}<p>{t("Arguments are too long. Review and approve on the Mac.")}</p>{/if}
          <button disabled={mac.busy || !pending.canApprove || !mac.caps.includes("tools.approve")} onclick={() => void mac.work(() => mac.approve(pending.id, true))}>{t("Approve")}</button>
          <button disabled={mac.busy || !mac.caps.includes("tools.approve")} onclick={() => void mac.work(() => mac.approve(pending.id, false))}>{t("Deny")}</button>
        </section>
      {/each}
    </div>
    <div class="chat-center">
      {#if !populated}<h1>{t("How can I help you today?")}</h1>{/if}
      <div class="jump-latest-row"><button id="jump-latest" hidden={follow} onclick={bottom}>{t("Jump to the latest message ↓")}</button></div>
      {#if mac.writable && (mac.selected || mac.canCreate)}
        <div class="composer">
          <textarea id="chat-input" rows="1" aria-label={t("Message")} placeholder={t("Ask me anything…")} bind:this={input} bind:value={mac.draft} disabled={mac.turn.active || mac.busy || mac.loading} onkeydown={(event) => {
            if (event.key === "Enter" && !event.shiftKey && !event.isComposing) { event.preventDefault(); send(); }
          }}></textarea>
          <div class="composer-tools">
            <button class="icon-button" id="chat-tools" aria-label={t("Enable native tools for this turn")} title={t("Agent settings and disabled tools still apply. Approval follows Mac settings.")} aria-pressed={mac.tools} disabled={mac.busy || mac.turn.active || mac.loading} onclick={() => mac.tools = !mac.tools}><Icon name="wrench" /></button>
            {#if !mac.selected}
              <label class="composer-model"><Icon name="cpu" /><select aria-label={t("Agent")} bind:value={mac.agent} onchange={() => mac.tools = !!mac.agent} disabled={mac.busy}><option value="">{t("No agent")}</option>{#each mac.agents as a (a.id)}<option value={a.id}>{a.name}</option>{/each}</select></label>
            {:else}
              <span class="composer-model"><Icon name="cpu" />{mac.agents.find(a => a.id === mac.chats.find(row => row.id === mac.selected)?.agentId)?.name ?? t("No agent")}</span>
            {/if}
            <span class="composer-spacer"></span>
            <button id="chat-send" class="send-button" aria-label={mac.turn.active ? t("Stop generation") : t("Send message")} disabled={mac.turn.active ? mac.busy || !mac.caps.includes("chats.stop") : !canSend} onclick={() => mac.turn.active ? void mac.work(() => mac.stop()) : send()}>
              {#if mac.turn.active}<Icon name="stop" filled />{:else}<Icon name="arrow-up" />{/if}
            </button>
          </div>
        </div>
      {:else}<p>{t("Read-only connection")}</p>{/if}
      <p class="chat-status">{t("Mac conversations")}</p>
      {#if mac.error}<p class="chat-status" role="alert">{mac.error}</p>{/if}
    </div>
  {/if}
</section>

<style>
  .mac-approval { padding: .75rem; border: .0625rem solid var(--separator); border-radius: .5rem; overflow-wrap: anywhere; }
  .mac-approval pre { white-space: pre-wrap; overflow-wrap: anywhere; }
</style>
