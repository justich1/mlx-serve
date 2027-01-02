<script lang="ts">
  import { apiReference, curlExample } from "../lib/core/console";
  import { t } from "../lib/i18n/i18n";
  import type { App } from "../lib/app.svelte";

  let { app }: { app: App } = $props();
  const connection = $derived(app.connection);
  const base = $derived(connection.active.url);
  // The native app uses its own authenticated listener, not the inference server.
  const appBridge = $derived([
    { method: "POST", path: "/app/v1/auth/login", description: t("Exchange a web password for a temporary session key") },
    { method: "POST", path: "/app/v1/auth/logout", description: t("Revoke the current password session") },
    { method: "GET", path: "/app/v1/capabilities", description: t("List supported App Bridge capabilities") },
    { method: "GET", path: "/app/v1/chats", description: t("List saved Mac conversations without messages") },
    { method: "GET", path: "/app/v1/chats/{id}", description: t("Read user and assistant messages in a saved conversation") },
    { method: "GET", path: "/app/v1/chats/{id}/state", description: t("Read native turn state and pending tool approvals") },
    { method: "GET", path: "/app/v1/agents", description: t("List native agents") },
    { method: "GET", path: "/app/v1/processes", description: t("List running processes of native conversations") },
    { method: "GET", path: "/app/v1/library", description: t("List Mac files") },
    { method: "GET", path: "/app/v1/library/{id}", description: t("Download a Mac file") },
    { method: "POST", path: "/app/v1/library/{id}/trash", description: t("Move a shared Mac file to Trash after confirmation") },
    { method: "POST", path: "/app/v1/chats", description: t("Create a native conversation") },
    { method: "POST", path: "/app/v1/chats/{id}/turns", description: t("Send a native chat turn") },
    { method: "POST", path: "/app/v1/chats/{id}/stop", description: t("Stop a native chat turn") },
    { method: "POST", path: "/app/v1/approvals/{id}", description: t("Approve or deny a pending native tool") },
  ]);
</script>

<section class="api-screen">
  <h1>{t("API Reference")}</h1>
  <p>{t("mlx-serve endpoints. Host management routes are documented here; Studio does not execute them.")}</p>
  <h2>{t("Quick start")}</h2>
  <pre>{curlExample(base, connection.models)}</pre>
  <p>{t("Add your bearer header privately if the server requires a key. Keys are never included in these examples or links.")}</p>
  <div class="api-table">
    <table>
      <thead>
        <tr><th>{t("Method")}</th><th>{t("Path")}</th><th>{t("Description")}</th></tr>
      </thead>
      <tbody>
        {#each apiReference as row}
          <tr>
            <td>{row.method}</td>
            <td>
              <code>
                {#if row.method === "GET" && !row.path.includes("{")}
                  <a href={base + row.path} target="_blank" rel="noopener noreferrer">{row.path}</a>
                {:else}{row.path}{/if}
              </code>
            </td>
            <td>{t(row.description)}</td>
          </tr>
        {/each}
      </tbody>
    </table>
  </div>
  <div class="app-bridge-reference">
    <h2>App Bridge</h2>
    <p><strong>{t("Separate opt-in App Bridge")}</strong> — {t("Use the Mac workspace to connect to the native app with its own key. Write operations require explicit configuration.")}</p>
    <div class="api-table">
      <table>
        <thead>
          <tr><th>{t("Method")}</th><th>{t("Path")}</th><th>{t("Description")}</th></tr>
        </thead>
        <tbody>
          {#each appBridge as row}
            <tr><td>{row.method}</td><td><code>{row.path}</code></td><td>{row.description}</td></tr>
          {/each}
        </tbody>
      </table>
    </div>

  </div>
</section>
