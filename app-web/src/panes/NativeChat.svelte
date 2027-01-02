<script lang="ts">
  import { tick } from "svelte";
  import Icon from "../components/Icon.svelte";
  import Markdown from "../components/Markdown.svelte";
  import { copyText } from "../lib/clipboard";
  import { download } from "../lib/download";
  import type { MacToolCall, MacMessage, MacFile } from "../lib/core/app-bridge";
  import type { App } from "../lib/app.svelte";
  import { t } from "../lib/i18n/i18n";

  let { app }: { app: App } = $props();
  const mac = $derived(app.mac);
  const visibleMessages = $derived(mac.messages.filter(m => m.content.trim() || m.imageNames?.length || m.streaming || m.toolCalls?.length || m.truncationNotice || m.errorNotice));
  const populated = $derived(!!visibleMessages.length || mac.turn.active || mac.loading);
  const canSend = $derived(mac.writable && (mac.selected || mac.canCreate) && (!!mac.draft.trim() || !!mac.attachments.length) && !mac.loading && !mac.busy && !mac.models.loading);
  let picker = $state<HTMLInputElement>();
  function onDragOver(event: DragEvent) {
    if (event.dataTransfer?.types.includes("Files")) {
      event.preventDefault();
      event.dataTransfer.dropEffect = mac.canAttach ? "copy" : "none";
    }
  }
  function onDrop(event: DragEvent) {
    if (event.dataTransfer?.files.length) {
      event.preventDefault();
      mac.addAttachments(Array.from(event.dataTransfer.files));
    }
  }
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
  function messageText(message: MacMessage) {
    let source = message.content;
    for (const item of message.downloads ?? []) {
      if (item.reference) source = source.replaceAll(item.reference, item.file.name);
    }
    return source;
  }
  async function downloadFile(file: MacFile) {
    const client = mac.client;
    if (!client || !file.downloadable) return;
    await mac.work(async () => {
      const blob = await client.file(file.id);
      if (client === mac.client) download(blob, file.name);
    });
  }
  function toolPreview(call: MacToolCall) {
    let preview = call.arguments;
    try {
      const args = JSON.parse(call.arguments);
      if (args && typeof args === "object" && !Array.isArray(args)) {
        const keys = ["command", "cmd", "query", "path", "file", "url", "prompt", "text"];
        const value = keys.map(key => args[key]).find(value => typeof value === "string" && value.trim());
        preview = value ?? (Object.keys(args).length ? call.arguments : "");
      }
    } catch { /* The bridge may shorten long JSON arguments. */ }
    preview = preview.replace(/\s+/g, " ").trim();
    return preview.length > 240 ? preview.slice(0, 240) + "…" : preview;
  }
</script>

<section class="chat-screen live-chat" class:has-messages={populated} aria-label={t("Chat")} ondragover={onDragOver} ondrop={onDrop}>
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
            {#each m.imageNames ?? [] as name}
              <span class="native-attachment"><Icon name="paperclip" /><span>{name}</span></span>
            {/each}
            {#if m.content.trim()}
              <div class="message-text" class:markdown={m.role === "assistant"}>
                {#if m.role === "assistant"}<Markdown source={messageText(m)} />{:else}{m.content}{/if}
              </div>
            {/if}
            {#if m.role === "assistant" && !m.streaming && mac.caps.includes("chats.downloads") && messageText(m).includes("](sandbox:")}
              <p class="native-download-missing"><Icon name="circle-alert" />{t("File not found or outside a shared project folder.")}</p>
            {/if}
            {#if m.downloads?.length}
              <div class="native-downloads">
                {#each m.downloads as item (item.reference)}
                  <button disabled={mac.busy || !item.file.downloadable} title={item.file.downloadable ? t("Download") : t("File exceeds bridge download limit")} onclick={() => void downloadFile(item.file)}>
                    <Icon name="download" /><span>{item.file.name}</span><small>{(item.file.size / 1024 / 1024).toFixed(2)} MB</small>
                  </button>
                {/each}
              </div>
            {/if}
            {#each m.toolCalls ?? [] as call, i (i)}
              {@const running = mac.turn.active && call.running && call.result === undefined}
              {@const preview = toolPreview(call)}
              <details class="tool-card native-tool" class:running>
                <summary>
                  <Icon name="wrench" />
                  <code>{call.name}</code>
                  {#if preview}<span class="tool-headline" title={preview}>· {preview}</span>{/if}
                  <span class="native-tool-status">{call.result !== undefined ? t("Tool result") : running ? t("Running…") : t("No result recorded")}</span>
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
            {#if m.truncationNotice && !m.streaming}
              <p class="native-notice"><Icon name="circle-alert" />
                {#if m.truncationNotice.cause === "repetitionLoop"}
                  {t("Stopped — the model started repeating itself and the server cut the reply. Try rephrasing, or ask for a smaller piece of the task.")}
                {:else if m.truncationNotice.cause === "maxTokens"}
                  {t("Output truncated — max tokens (%@) reached. Try breaking the task into smaller steps, or raise “max tokens” in Settings.", [m.truncationNotice.maxTokens])}
                {:else}{t("Stopped")}{/if}
              </p>
            {/if}
            {#if m.errorNotice}
              <div class="native-notice failed">
                <Icon name="circle-alert" />
                <div>
                  <strong>{m.errorNotice.kind === "contextOverflow" ? t("Model ran out of context size") : t("Something went wrong")}</strong>
                  {#if m.errorNotice.kind === "contextOverflow"}
                    <div>{m.errorNotice.neededTokens != null && m.errorNotice.contextLength != null
                      ? t("This request needed %@ tokens, but the model's context window holds only %@.", [m.errorNotice.neededTokens, m.errorNotice.contextLength])
                      : t("This request was larger than the model's context window.")}</div>
                  {:else}<div>{m.errorNotice.message}</div>{/if}
                </div>
              </div>
            {/if}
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
          {#if mac.attachments.length}
            <div class="native-attachments">
              {#each mac.attachments as file, i (i)}
                <span class="native-attachment"><Icon name="paperclip" /><span title={file.name}>{file.name}</span><button aria-label={t("Remove file")} disabled={!mac.canAttach} onclick={() => mac.removeAttachment(i)}><Icon name="x" /></button></span>
              {/each}
            </div>
          {/if}
          <textarea id="chat-input" rows="1" aria-label={t("Message")} placeholder={t("Ask me anything…")} bind:this={input} bind:value={mac.draft} disabled={mac.turn.active || mac.busy || mac.loading} onkeydown={(event) => {
            if (event.key === "Enter" && !event.shiftKey && !event.isComposing) { event.preventDefault(); send(); }
          }}></textarea>
          <div class="composer-tools">
            {#if mac.caps.includes("chats.attachments")}
              <input id="native-attachments" type="file" multiple hidden bind:this={picker} onchange={() => {
                if (picker?.files) mac.addAttachments(Array.from(picker.files));
                if (picker) picker.value = "";
              }} />
              <button class="icon-button" aria-label={t("Attach files")} title={t("Attach files")} disabled={!mac.canAttach} onclick={() => picker?.click()}><Icon name="paperclip" /></button>
            {/if}
            <button class="icon-button" id="chat-tools" aria-label={t("Enable native tools for this turn")} title={t("Agent settings and disabled tools still apply. Approval follows Mac settings.")} aria-pressed={mac.tools} disabled={mac.busy || mac.turn.active || mac.loading} onclick={() => mac.tools = !mac.tools}><Icon name="wrench" /></button>
            {#if !mac.selected}
              <label class="composer-model"><Icon name="cpu" /><select aria-label={t("Agent")} bind:value={mac.agent} onchange={() => mac.tools = !!mac.agent} disabled={mac.busy}><option value="">{t("No agent")}</option>{#each mac.agents as a (a.id)}<option value={a.id}>{a.name}</option>{/each}</select></label>
            {:else}
              <span class="composer-model"><Icon name="cpu" />{mac.agents.find(a => a.id === mac.chats.find(row => row.id === mac.selected)?.agentId)?.name ?? t("No agent")}</span>
            {/if}
            {#if mac.caps.includes("models.list")}
              <label class="composer-model native-model" title={mac.currentAgent?.modelLocked ? t("The agent has a fixed model.") : t("Shared Mac model selection")}>
                <Icon name="cpu" />
                <select id="native-model-select" aria-label={t("Model")} value={mac.chosenModel}
                  disabled={mac.busy || mac.loading || mac.turn.active || mac.models.active || mac.models.loading || mac.currentAgent?.modelLocked || !mac.caps.includes("models.select")}
                  onchange={(event) => {
                    const value = event.currentTarget.value;
                    event.currentTarget.value = mac.chosenModel;
                    if (value) void mac.work(() => mac.chooseModel(value));
                  }}>
                  {#if !mac.models.models.some(model => model.id === mac.chosenModel)}<option value={mac.chosenModel}>{mac.currentAgent?.modelLocked ? t("The agent's model is not available on the Mac.") : t("Select a model")}</option>{/if}
                  {#each mac.models.models as model (model.id)}
                    <option value={model.id}>{model.name}{model.detail ? " · " + model.detail : ""}</option>
                  {/each}
                </select>
              </label>
            {/if}
            <span class="composer-spacer"></span>
            <button id="chat-send" class="send-button" aria-label={mac.turn.active ? t("Stop generation") : t("Send message")} disabled={mac.turn.active ? mac.busy || !mac.caps.includes("chats.stop") : !canSend} onclick={() => mac.turn.active ? void mac.work(() => mac.stop()) : send()}>
              {#if mac.turn.active}<Icon name="stop" filled />{:else}<Icon name="arrow-up" />{/if}
            </button>
          </div>
        </div>
      {:else}<p>{t("Read-only connection")}</p>{/if}
      <p class="chat-status">{t("Mac conversations")}{#if mac.models.loading} · {t("Loading model…")}{:else if mac.currentAgent?.modelLocked} · {t("The agent has a fixed model.")}{:else if mac.models.loadedName} · {t("Loaded on server")}: {mac.models.loadedName}{/if}</p>
      {#if mac.error}<p class="chat-status" role="alert">{mac.error}</p>{/if}
    </div>
  {/if}
</section>

<style>
  .native-model { max-width: min(18rem, 55%); }
  .native-model select { max-width: 100%; min-width: 0; }
  .native-downloads { display: flex; flex-wrap: wrap; gap: .5rem; margin: .5rem 0; }
  .native-downloads button { display: flex; align-items: center; gap: .5rem; padding: .5rem .75rem; border: .0625rem solid var(--separator); border-radius: .5rem; max-width: 100%; }
  .native-downloads span { overflow-wrap: anywhere; }
  .native-downloads small { color: var(--text-secondary); flex-shrink: 0; }
  .native-attachments { display: flex; flex-wrap: wrap; gap: .375rem; padding: .5rem; }
  .native-attachment { display: inline-flex; align-items: center; gap: .375rem; max-width: 100%; padding: .375rem; border: .0625rem solid var(--separator); border-radius: .5rem; font-size: .75rem; }
  .native-attachment span { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .native-attachment button { flex-shrink: 0; }
  .native-tool-status { margin-left: auto; flex-shrink: 0; }
  .native-tool-status + .tool-chevron { margin-left: 0; }
  .native-download-missing, .native-notice { display: flex; align-items: flex-start; gap: .375rem; color: var(--text-secondary); font-size: .75rem; margin: .5rem 0; overflow-wrap: anywhere; }
  .native-download-missing :global(.icon), .native-notice :global(.icon) { color: var(--system-orange); flex-shrink: 0; }
  .native-notice.failed :global(.icon) { color: var(--status-error); }
  .mac-approval { padding: .75rem; border: .0625rem solid var(--separator); border-radius: .5rem; overflow-wrap: anywhere; }
  .mac-approval pre { white-space: pre-wrap; overflow-wrap: anywhere; }
</style>
