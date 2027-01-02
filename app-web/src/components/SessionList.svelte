<script lang="ts">
  import { getApp } from "../lib/app.svelte";
  import { t } from "../lib/i18n/i18n";
  import SessionDialog from "../panes/chat/SessionDialog.svelte";
  import NativeSessionDialog from "../panes/chat/NativeSessionDialog.svelte";
  import type { MacChat } from "../lib/core/app-bridge";
  import Icon from "./Icon.svelte";

  const app = getApp();
  const { chat, mac, router } = app;
  let actions = $state("");
  let nativeActions = $state("");
  const label = (title: string) => (title === "New Chat" ? t("New Chat") : title);
</script>

{#snippet nativeRow(s: MacChat)}
  <div class="session-entry native-session">
    <button class="nav-row" class:active={router.view === "native-chat" && s.id === mac.selected} title={label(s.title)} disabled={mac.busy} onclick={() => app.openNative(s.id)}>
      <Icon name="message-square" /><span>{label(s.title)}</span>
    </button>
    {#if mac.caps.includes("chats.rename") || mac.caps.includes("chats.delete")}
      <button class="session-actions" aria-label={t("Actions for %@", [s.title])} disabled={mac.busy} onclick={() => nativeActions = s.id}>⋯</button>
    {/if}
  </div>
{/snippet}
{#if mac.client}
  <h2 class="nav-heading">{t("Mac conversations")}</h2>
  {#each mac.chats.filter(s => !s.agentId || !mac.agents.some(a => a.id === s.agentId)) as s (s.id)}
    {@render nativeRow(s)}
  {/each}
  {#each mac.agents.filter(a => mac.chats.some(s => s.agentId === a.id)) as agent (agent.id)}
    <h3 class="nav-heading"><Icon name="cpu" /> {agent.name}</h3>
    {#each mac.chats.filter(s => s.agentId === agent.id) as s (s.id)}
      {@render nativeRow(s)}
    {/each}
  {/each}
  {#if !mac.chats.length}<p class="sidebar-note">{t("No conversations yet")}</p>{/if}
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

{#if nativeActions}<NativeSessionDialog id={nativeActions} onclose={() => (nativeActions = "")} />{/if}
