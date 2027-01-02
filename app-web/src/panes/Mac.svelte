<script lang="ts">
  import { untrack } from "svelte";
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
  async function connect() {
    await mac.work(async () => {
      if (await mac.connect(key)) {
        key = "";
        if (!showFiles && !showProcesses) app.openNative(mac.chats[0]?.id ?? "");
      }
    });
  }
</script>

<section class="api-screen mac-bridge">
  <h1>{t(showFiles ? "Mac files" : showProcesses ? "Agent processes" : "Mac workspace")}</h1>
  {#if !mac.client}
    <p>{t("Connect to the native app using its separate App Bridge key. The key stays in this page only.")}</p>
    <p>{t("Use the existing Studio address. No separate reverse proxy route is required.")}</p>
    <form novalidate onsubmit={(e) => { e.preventDefault(); void connect(); }}>
      <label>{t("App Bridge URL")} <input aria-label={t("App Bridge URL")} bind:value={mac.url} type="url" autocomplete="off" /></label>
      <label>{t("App Bridge key")} <input aria-label={t("App Bridge key")} bind:value={key} type="password" autocomplete="off" /></label>
      <button type="submit" disabled={mac.busy || !key || !mac.url.trim()}>{t("Connect")}</button>
    </form>
  {:else}
    <div class="mac-bridge-toolbar">
      <button onclick={() => app.openNative(mac.selected || mac.chats[0]?.id || "")}>{t("Mac conversations")}</button>
      {#if mac.caps.includes("library.list")}<button onclick={() => app.go("mac-files")}>{t("Mac files")}</button>{/if}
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
      {#each listing.folders as [name,count] (name)}
        <button class="mac-file mac-folder" onclick={() => folder = [...folder,name]}><Icon name="folder" /><span>{name}</span><small>{count}</small><span>›</span></button>
      {/each}
      {#each listing.files as file (file.id)}
        <div class="mac-file">
          <span>{file.name} · {file.size < 1024 ? file.size + " B" : file.size < 1048576 ? (file.size / 1024).toFixed(1) + " KB" : (file.size / 1048576).toFixed(2) + " MB"}</span>
          <button disabled={mac.busy || !file.downloadable} onclick={() => void mac.work(async () => {
            const blob = await mac.client?.file(file.id);
            if (blob) download(blob, file.name);
          })}>{t("Download")}</button>
          {#if !file.downloadable}<span>{t("File exceeds bridge download limit")}</span>{/if}
        </div>
      {/each}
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

<style>
  .mac-bridge form, .mac-bridge-toolbar { display: flex; flex-wrap: wrap; gap: .75rem; align-items: end; margin: 1rem 0; }
  .mac-bridge form label { display: flex; flex-direction: column; gap: .25rem; }
  .mac-bridge input { max-width: 100%; }
  .mac-process { border: .0625rem solid var(--separator); border-radius: .5rem; padding: .75rem; margin: .5rem 0; display: grid; gap: .5rem; }
  .mac-process-heading { display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: .5rem; }
  .mac-process code { overflow-wrap: anywhere; white-space: pre-wrap; }
  .mac-breadcrumb { display: flex; flex-wrap: wrap; align-items: center; gap: .25rem; margin: .75rem 0; overflow-wrap: anywhere; }
  .mac-folder { width: 100%; text-align: left; }
  .mac-folder span:first-of-type { flex: 1; min-width: 0; }
  .mac-folder small { color: var(--text-secondary); }
  .mac-file { padding: .75rem; border: 0.0625rem solid var(--separator); border-radius: .5rem; overflow-wrap: anywhere; display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: .5rem; margin: .5rem 0; }
</style>
