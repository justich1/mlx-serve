<script lang="ts">
  import type { App } from "../lib/app.svelte";
  import { download } from "../lib/download";
  import { t } from "../lib/i18n/i18n";

  let { app }: { app: App } = $props();
  const mac = $derived(app.mac);
  let key = $state("");
  let showFiles = $state(false);
  async function connect() {
    await mac.work(async () => {
      if (await mac.connect(key)) {
        key = "";
        app.openNative(mac.chats[0]?.id ?? "");
      }
    });
  }
</script>

<section class="api-screen mac-bridge">
  <h1>{t("Mac workspace")}</h1>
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
      {#if mac.caps.includes("library.list")}<button onclick={() => { showFiles = true; void mac.work(() => mac.refreshFiles()); }}>{t("Mac files")}</button>{/if}
      <button disabled={mac.busy} onclick={() => void mac.work(() => showFiles ? mac.refreshFiles() : mac.refresh())}>{t("Refresh")}</button>
      <button onclick={() => { mac.disconnect(); key = ""; showFiles = false; }}>{t("Disconnect")}</button>
    </div>
    {#if showFiles}
      <p>{t("Generated media, saved chat attachments and linked project files from the Mac. Browser files stay in the original Library.")}</p>
      {#if !mac.files.length}<p>{t("No files found")}</p>{/if}
      {#each mac.files as file (file.id)}
        <div class="mac-file">
          <span>{file.name} · {(file.size / 1024 / 1024).toFixed(2)} MB</span>
          <button disabled={mac.busy || !file.downloadable} onclick={() => void mac.work(async () => {
            const blob = await mac.client?.file(file.id);
            if (blob) download(blob, file.name);
          })}>{t("Download")}</button>
          {#if !file.downloadable}<span>{t("File exceeds bridge download limit")}</span>{/if}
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
  .mac-file { padding: .75rem; border: 0.0625rem solid var(--separator); border-radius: .5rem; overflow-wrap: anywhere; display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: .5rem; margin: .5rem 0; }
</style>
