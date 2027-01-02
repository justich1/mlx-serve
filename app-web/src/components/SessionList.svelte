<script lang="ts">
  import { getApp } from "../lib/app.svelte";
  import { t } from "../lib/i18n/i18n";
  import SessionDialog from "../panes/chat/SessionDialog.svelte";
  import Icon from "./Icon.svelte";

  const app = getApp();
  const { chat, mac, router } = app;
  let actions = $state("");
  const label = (title: string) => (title === "New Chat" ? t("New Chat") : title);
</script>

{#if mac.client}
  <h2 class="nav-heading">{t("Mac conversations")}</h2>
  {#each mac.chats as s (s.id)}
    <div class="session-entry native-session">
      <button class="nav-row" class:active={router.view === "native-chat" && s.id === mac.selected} title={label(s.title)} disabled={mac.busy} onclick={() => app.openNative(s.id)}>
        <Icon name="message-square" /><span>{label(s.title)}</span>
      </button>
    </div>
  {:else}
    <p class="sidebar-note">{t("No conversations yet")}</p>
  {/each}
  <div class="nav-heading sessions-heading">
    <h2>{t("Browser conversations")}</h2>
    <button class="icon-button small" aria-label={t("New browser chat")} onclick={() => chat.newChat()}><Icon name="plus" /></button>
  </div>
{/if}
{#each chat.c.sessions as s (s.id)}
  <div class="session-entry">
    <button class="nav-row" class:active={router.view === "chat" && s.id === chat.c.active.id} title={label(s.title)} onclick={() => chat.selectSession(s.id)}>
      <Icon name="message-square" /><span>{label(s.title)}</span>
    </button>
    <button class="session-actions" aria-label={t("Actions for %@", [s.title])} onclick={() => (actions = s.id)}>⋯</button>
  </div>
{/each}
{#if actions}<SessionDialog id={actions} onclose={() => (actions = "")} />{/if}
