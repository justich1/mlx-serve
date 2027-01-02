<script lang="ts">
  import { onDestroy, untrack } from "svelte";
  import Dialog from "../components/Dialog.svelte";
  import { macPreview } from "../lib/core/mac-preview";
  import type { MacFile } from "../lib/core/app-bridge";
  import Icon from "../components/Icon.svelte";
  import type { App } from "../lib/app.svelte";
  import { download } from "../lib/download";
  import { t } from "../lib/i18n/i18n";

  let { app }: { app: App } = $props();
  const mac = $derived(app.mac);
  let key = $state("");
  const showFiles = $derived(app.router.view === "mac-files");
  const showProcesses = $derived(app.router.view === "mac-processes");
  let folder = $state<string[]>([]);
  let requested = $state("");
  const fileFolder = (file: { folderPath?: string[] }) => file.folderPath?.length ? file.folderPath : [t("Unsorted files")];
  const listing = $derived.by(() => {
    const folders = new Map<string, number>();
    const files = mac.files.filter(file => {
      const path = fileFolder(file);
      if (!folder.every((name, i) => path[i] === name)) return false;
      const child = path[folder.length];
      if (child === undefined) return true;
      folders.set(child, (folders.get(child) ?? 0) + 1);
      return false;
    });
    return { folders: [...folders].sort(([a],[b]) => a.localeCompare(b)), files: files.sort((a,b) => a.name.localeCompare(b.name)) };
  });
  $effect(() => {
    const pane = showFiles ? "files" : showProcesses ? "processes" : "";
    if (!pane || !mac.client) { requested = ""; return; }
    if (requested !== pane && !mac.busy) {
      requested = pane;
      if (showFiles && mac.caps.includes("library.list")) untrack(() => void mac.work(() => mac.refreshFiles()));
      if (showProcesses && mac.caps.includes("processes.list")) untrack(() => void mac.work(() => mac.refreshProcesses()));
    }
  });
  let opened = $state<{ file: MacFile; url: string; kind: "image" | "audio" | "video" } | null>(null);
  let deleting = $state<MacFile | null>(null);
  let mediaError = $state(false);
  let live = true;
  function closePreview() {
    if (opened) URL.revokeObjectURL(opened.url);
    opened = null;
    mediaError = false;
  }
  onDestroy(() => { live = false; closePreview(); });
  $effect(() => {
    if (!showFiles || !mac.client) untrack(() => { closePreview(); deleting = null; });
  });
  const size = (n: number) => n < 1024 ? n + " B" : n < 1048576 ? (n / 1024).toFixed(1) + " KB" : (n / 1048576).toFixed(2) + " MB";
  async function preview(file: MacFile) {
    const format = macPreview(file.name), client = mac.client;
    if (!format || !client || !file.downloadable) return;
    await mac.work(async () => {
      const blob = await client.file(file.id);
      if (!live || !showFiles || client !== mac.client) return;
      closePreview();
      opened = { file, kind: format.kind, url: URL.createObjectURL(blob.slice(0, blob.size, format.mime)) };
    });
  }
  async function downloadFile(file: MacFile) {
    const client = mac.client;
    if (!client || !file.downloadable) return;
    await mac.work(async () => {
      const blob = await client.file(file.id);
      if (live && client === mac.client) download(blob, file.name);
    });
  }
  async function trashFile(file: MacFile) {
    const client = mac.client;
    if (!client || !file.trashVersion || !mac.caps.includes("library.trash")) return;
    await mac.work(async () => {
      await client.trashFile(file.id, file.trashVersion!);
      if (client === mac.client) {
        mac.files = mac.files.filter(item => item.id !== file.id);
        await mac.refreshFiles();
      }
    });
  }
  async function connect() {
    await mac.work(async () => {
      const credential = key;
      key = "";
      if (await mac.connect(credential)) {
        if (!showFiles && !showProcesses) app.openNative(mac.chats[0]?.id ?? "");
      }
    });
  }
</script>

<section class="api-screen mac-bridge" class:mac-library={showFiles}>
  <h1>{t(showFiles ? "Mac files" : showProcesses ? "Agent processes" : "Mac workspace")}</h1>
  {#if !mac.client}
    <p>{t("Sign in with the password set in Mac Settings, or the existing App Bridge key.")}</p>
    <p>{t("Use the existing Studio address. No separate reverse proxy route is required.")}</p>
    <form novalidate onsubmit={(e) => { e.preventDefault(); void connect(); }}>
      <label>{t("App Bridge URL")} <input aria-label={t("App Bridge URL")} bind:value={mac.url} type="url" autocomplete="off" /></label>
      <label>{t("Password or App Bridge key")} <input aria-label={t("Password or App Bridge key")} bind:value={key} type="password" autocomplete="current-password" /></label>
      <button type="submit" disabled={mac.busy || !key || !mac.url.trim()}>{t("Connect")}</button>
    </form>
  {:else}
    <div class="mac-bridge-toolbar">
      <button onclick={() => app.openNative(mac.selected || mac.chats[0]?.id || "")}>{t("Mac conversations")}</button>
      {#if !showFiles && mac.caps.includes("library.list")}<button onclick={() => app.go("mac-files")}>{t("Mac files")}</button>{/if}
      <button disabled={mac.busy} onclick={() => void mac.work(() => showFiles ? mac.refreshFiles() : showProcesses ? mac.refreshProcesses() : mac.refresh())}>{t("Refresh")}</button>
      <button onclick={() => { mac.disconnect(); key = ""; folder = []; }}>{t("Disconnect")}</button>
    </div>
    {#if showFiles}
      {#if !mac.projectFoldersEnabled}<p>{t("To browse all project files, configure libraryRoots in App Bridge on the Mac.")}</p>{/if}
      {#if mac.filesLimited}<p role="status">{t("The shared project listing reached its limit. Share smaller folders.")}</p>{/if}
      <nav class="mac-breadcrumb" aria-label={t("Mac files")}>
        <button id="mac-folder-root" onclick={() => folder = []}>{t("Mac files")}</button>
        {#each folder as name, i}<span>/</span><button onclick={() => folder = folder.slice(0, i + 1)}>{name}</button>{/each}
      </nav>
      {#if folder.length}<button class="mac-back" onclick={() => folder = folder.slice(0,-1)}>← {t("Back")}</button>{/if}
      {#if !listing.files.length && !listing.folders.length}<p>{mac.busy ? t("Loading") : t("No files found")}</p>{/if}
      <div class="mac-grid">
        {#each listing.folders as [name,count] (name)}
          <button class="mac-folder" onclick={() => folder = [...folder,name]}><Icon name="folder" /><span class="mac-folder-name">{name}</span><small>{count}</small><span aria-hidden="true">›</span></button>
        {/each}
        {#each listing.files as file (file.id)}
          {@const format = macPreview(file.name)}
          <article class="mac-file">
            <div class="mac-file-heading">
              <div class="mac-file-icon"><Icon name={format?.kind === "image" ? "image" : format?.kind === "video" ? "film" : format?.kind === "audio" ? "music" : "file"} /></div>
              <div class="mac-file-title"><strong title={file.name}>{file.name}</strong><small>{size(file.size)}</small></div>
            </div>
            <div class="mac-file-actions">
              {#if format && file.downloadable}
                <button class="mac-preview" disabled={mac.busy} onclick={() => void preview(file)}><Icon name={format.kind === "image" ? "image" : "play"} />{format.kind === "image" ? t("Preview") : t("Play")}</button>
              {/if}
              <button class="mac-download" disabled={mac.busy || !file.downloadable} title={file.downloadable ? t("Download") : t("File exceeds bridge download limit")} onclick={() => void downloadFile(file)}><Icon name="download" />{t("Download")}</button>
              {#if file.trashVersion && mac.caps.includes("library.trash")}<button class="mac-trash" disabled={mac.busy} title={t("Move to Trash")} aria-label={t("Move to Trash")} onclick={() => deleting = file}><Icon name="trash" /></button>{/if}
            </div>
            {#if !file.downloadable}<small>{t("File exceeds bridge download limit")}</small>{/if}
          </article>
        {/each}
      </div>
    {:else if showProcesses}
      <p>{t("Live background processes tracked by the native agent engine. Other system processes are not shown.")}</p>
      {#if !mac.caps.includes("processes.list")}<p>{t("Process overview requires an updated App Bridge with chat turns enabled.")}</p>
      {:else if !mac.processes.length}<p>{mac.busy ? t("Loading") : t("No running agent processes")}</p>{/if}
      {#each mac.processes as process (process.handle)}
        <div class="mac-process">
          <div class="mac-process-heading"><strong>{process.handle} · PID {process.pid}</strong><span>{t("Running")}{process.sandboxed ? " · Sandbox" : ""}</span></div>
          <code>{process.command}</code>
          <div class="mac-process-heading"><button onclick={() => app.openNative(process.sessionId)}>{process.sessionTitle}</button>
            <small>{new Date(process.startedAt).toLocaleString()}</small></div>
        </div>
      {/each}
    {/if}
  {/if}
  {#if mac.error}<p role="alert">{mac.error}</p>{/if}
</section>

{#if opened}
  {@const item = opened}
  <Dialog title={item.file.name} base="library-dialog" bare onclose={closePreview}>
    {#snippet children(close)}
      <div class="section-bar"><h2>{item.file.name}</h2><button aria-label={t("Close")} onclick={close}>{t("Close")}</button></div>
      {#if item.kind === "image"}
        <img alt={item.file.name} src={item.url} onerror={() => mediaError = true} />
      {:else if item.kind === "audio"}
        <audio controls preload="metadata" src={item.url} onerror={() => mediaError = true}></audio>
      {:else}
        <!-- svelte-ignore a11y_media_has_caption -->
        <video controls preload="metadata" src={item.url} onerror={() => mediaError = true}></video>
      {/if}
      {#if mediaError}<p role="status">{t("This file cannot be previewed in your browser. Download it to open it locally.")}</p>{/if}
      <div class="form-actions"><button disabled={mac.busy} onclick={() => void downloadFile(item.file)}>{t("Download")}</button></div>
    {/snippet}
  </Dialog>
{/if}
{#if deleting}
  {@const item = deleting}
  <Dialog title={t("Move to Trash")} base="library-dialog" bare onclose={() => deleting = null}>
    {#snippet children(close)}
      <h2>{t("Move to Trash")}</h2>
      <p>{t("Move %@ to the Mac Trash?", [item.name])}</p>
      <div class="form-actions"><button onclick={close}>{t("Cancel")}</button><button id="mac-confirm-trash" disabled={mac.busy} onclick={() => { const file = item; close(); void trashFile(file); }}>{t("Move to Trash")}</button></div>
    {/snippet}
  </Dialog>
{/if}

<style>
  .mac-bridge form, .mac-bridge-toolbar { display: flex; flex-wrap: wrap; gap: .75rem; align-items: end; margin: 1rem 0; }
  .mac-bridge form label { display: flex; flex-direction: column; gap: .25rem; }
  .mac-bridge input { max-width: 100%; }
  .mac-process { border: .0625rem solid var(--separator); border-radius: .5rem; padding: .75rem; margin: .5rem 0; display: grid; gap: .5rem; }
  .mac-process-heading { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: .5rem; }
  .mac-process code { overflow-wrap: anywhere; white-space: pre-wrap; }
  .mac-breadcrumb { display: flex; flex-wrap: wrap; align-items: center; gap: .25rem; margin: .75rem 0; overflow-wrap: anywhere; }
  .mac-library { max-width: 77rem; margin-inline: auto; width: 100%; }
  .mac-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(min(100%, 16rem), 1fr)); gap: .75rem; margin-top: .75rem; align-items: stretch; }
  .mac-file, .mac-folder { padding: .8rem; border: .0625rem solid var(--separator); border-radius: .65rem; background: var(--surface-bar); min-width: 0; text-align: left; }
  .mac-folder { display: flex; align-items: center; gap: .65rem; }
  .mac-folder-name { flex: 1; min-width: 0; overflow-wrap: anywhere; }
  .mac-folder small, .mac-file small { color: var(--text-secondary); }
  .mac-folder:hover { background: var(--surface-control); }
  .mac-file { display: flex; flex-direction: column; gap: .7rem; }
  .mac-file-heading { display: flex; align-items: center; gap: .65rem; }
  .mac-file-icon { flex-shrink: 0; display: grid; place-items: center; width: 2.5rem; height: 2.5rem; border-radius: .5rem; background: var(--surface-control); }
  .mac-file-title { display: flex; flex-direction: column; gap: .3rem; min-width: 0; }
  .mac-file-title strong { overflow-wrap: anywhere; font-weight: 600; }
  .mac-file-actions { display: flex; align-items: center; flex-wrap: wrap; gap: .35rem; margin-top: auto; }
  .mac-file-actions button { display: inline-flex; align-items: center; gap: .3rem; }
  .mac-file-actions button :global(.icon) { width: .9rem; height: .9rem; }
</style>
