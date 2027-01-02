<script lang="ts">
  import Dialog from "../../components/Dialog.svelte";
  import { getApp } from "../../lib/app.svelte";
  import { t } from "../../lib/i18n/i18n";

  let { id, onclose }: { id: string; onclose: () => void } = $props();
  const mac = getApp().mac;
  const session = mac.chats.find(s => s.id === id);
  let title = $state(session?.title ?? "");
  let confirming = $state(false);
  async function rename(event: SubmitEvent, close: () => void) {
    event.preventDefault();
    if (!title.trim()) return;
    await mac.work(async () => { await mac.renameChat(id, title); close(); });
  }
  async function remove(close: () => void) {
    await mac.work(async () => { await mac.deleteChat(id); close(); });
  }
</script>

{#if session}
  <Dialog title={confirming ? t("Delete Chat") : t("Chat")} {onclose}>
    {#snippet children(close)}
      {#if confirming}
        <p>{t("Delete “%@”? This can't be undone.", [session.title])}</p>
        <button id="native-confirm-delete" disabled={mac.busy} onclick={() => void remove(close)}>{t("Delete")}</button>
        <button disabled={mac.busy} onclick={close}>{t("Cancel")}</button>
      {:else}
        {#if mac.caps.includes("chats.rename")}
          <form onsubmit={(e) => void rename(e, close)}>
            <label>{t("Rename")}<input name="title" bind:value={title} required maxlength="100" disabled={mac.busy}/></label>
            <button type="submit" disabled={mac.busy || !title.trim()}>{t("Save")}</button>
          </form>
        {/if}
        {#if mac.caps.includes("chats.delete")}
          <button id="native-delete-chat" disabled={mac.busy} onclick={() => confirming = true}>{t("Delete Chat…")}</button>
        {/if}
      {/if}
      {#if mac.error}<p role="alert" class="error-message">{mac.error}</p>{/if}
    {/snippet}
  </Dialog>
{/if}
