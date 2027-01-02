# MLX-Serve App Bridge přes stávající HTTPS proxy a VPN/LAN

Proxy, HTTPS adresa, VPN i běžný port MLX-Serve zůstávají beze změny. Server na portu 11234 sám předává podporované požadavky App Bridge na interní listener nativní aplikace; port 11235 se do sítě neotevírá.

```text
Prohlížeč ─ HTTPS ─ stávající proxy ─ VPN ─ Mac:11234
                                         ├─ Studio a inference
                                         └─ /app/v1/* → 127.0.0.1:11235 (nativní aplikace)
```

## Nastavení na Macu

Vytvoř konfiguraci podle [README](../README.md#připojení-webu-k-nativní-aplikaci-app-bridge). Do `allowedOrigins` přidej stávající HTTPS adresu Studia bez cesty a bez koncového lomítka. Zachovej svůj původní 64znakový hexadecimální klíč.

```json
{
  "token": "TVUJ_STAVAJICI_64ZNAKOVY_HEX_KLIC",
  "allowedOrigins": ["http://localhost:11234", "http://127.0.0.1:11234", "https://studio.example.com"],
  "allowTurns": true
}
```

`allowTurns: false` ponechá pouze čtení. Dřívější položky `listenAddress` a `trustedProxyAddresses` se ignorují; interní listener je vždy na loopbacku. Soubor ponech s právy 600. Aktualizuj/sestav obě binárky (server a nativní aplikaci), restartuj aplikaci a její server.

## Připojení

1. Otevři svou stávající HTTPS adresu Studia.
2. Vyber **Pracovní prostor Macu** a ponech předvyplněnou adresu.
3. Zadej heslo nastavené na Macu v **Nastavení → Server → Heslo pro přihlášení na web (App Bridge)** nebo původní samostatný klíč App Bridge.

Přihlášení heslem používá `POST /app/v1/auth/login` s JSON tělem `{"password":"…"}` a povolenou hlavičkou Origin. Nativní aplikace vrátí dočasný klíč relace, který web drží pouze v paměti. `POST /app/v1/auth/logout` s dočasným klíčem relaci zneplatní. Heslo nemění API klíč inference ani autentizaci proxy.

Klíč se přenáší v hlavičce `X-App-Bridge-Key`, nezávisle na existujícím přihlášení proxy a inference API. Server zachovává vlastní kontrolu browser originu a inference API klíče, pokud je zapnutá. Nativní aplikace ještě nezávisle kontroluje klíč App Bridge a povolené originy. Relay neposílá cookies ani autorizační hlavičky proxy do aplikace. Existující proxy musí předávat obvyklé HTTP požadavky a jejich hlavičky na port 11234, stejně jako u inference API.

Bez klíče má `/app/v1/capabilities` vrátit 401 (případně nejprve přihlašovací odpověď proxy). S platným klíčem vrací JSON. 403 značí nepovolený origin nebo síťovou/autentizační politiku; pokud server již vyžaduje `--allow-origins`, musí v jeho nastavení zůstat stávající origin Studia povolený. 503 znamená, že nativní App Bridge není dostupný. Přímý vzdálený HTTP přístup bez HTTPS není webovým klientem podporován.

## Ověření

Po sestavení na Macu spusť `bash app/test.sh`, `zig build check` a `zig build test -Dtest-filter="App Bridge"`. Při běžící aplikaci ověř lokální relay pomocí `python3 tests/test_app_bridge.py` (jen čtení). Zkontroluj, že ve stávajícím HTTPS Studiu funguje seznam konverzací, odeslání zprávy, schválení nástroje a stažení souboru z Macu. Nová cesta nevyžaduje jinou konfiguraci reverzní proxy.
