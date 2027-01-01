# MLX-Serve App Bridge přes HTTPS reverzní proxy a VPN/LAN

Prohlížeč používá jednu HTTPS adresu Studia; samostatný klíč App Bridge se předává v hlavičce `X-App-Bridge-Key`. Existující autentizace proxy (např. HTTP Basic nebo přihlašovací cookie) zůstává nezávislá. Klíč neposílej v URL ani ho nezapisuj do logů proxy.

```text
Prohlížeč v LAN ── HTTPS ── existující proxy ── VPN ── Mac
                              /app/v1/*       → port 11235 (App Bridge)
                              ostatní cesty    → port 11234 (Studio / inference)
```

## 1. Nastavení Macu

Nejprve vytvoř konfiguraci a vygeneruj klíč podle [README](../README.md#připojení-webu-k-nativní-aplikaci-app-bridge). Pak v `~/.mlx-serve/app-bridge.json` ponech původní 64znakový klíč a uprav nastavení.

### Proxy běží přímo na Macu

Ponech výchozí listener na `127.0.0.1:11235` (vynech položky `listenAddress` a `trustedProxyAddresses`). Do `allowedOrigins` přidej přesnou HTTPS adresu webu bez podadresáře a koncového lomítka. `allowTurns` nastav na `true`, pokud chceš z webu odesílat zprávy a schvalovat nástroje; `false` je pouze čtení.

### Proxy běží na serveru a připojuje se k Macu přes VPN

Příklad konfigurace (adresy a doména jsou pouze příklady; zachovej svůj původní klíč):

```json
{
  "token": "TVUJ_STAVAJICI_64ZNAKOVY_HEX_KLIC",
  "allowedOrigins": ["https://studio.example.com"],
  "allowTurns": true,
  "listenAddress": "100.72.1.5",
  "trustedProxyAddresses": ["100.72.1.9"]
}
```

- `listenAddress`: skutečná privátní IPv4 adresa VPN/LAN rozhraní Macu.
- `trustedProxyAddresses`: skutečná zdrojová IPv4 adresa proxy, jak ji vidí Mac (může se lišit od adresy klienta).
- `allowedOrigins`: přesná veřejná HTTPS adresa Studia, například `https://studio.example.com` nebo `https://studio.example.com:8443`; bez cesty a bez lomítka.
- Pro soubor nastav `chmod 600 ~/.mlx-serve/app-bridge.json`, poté restartuj aplikaci a její server.

Listener odmítne wildcard adresu `0.0.0.0`, veřejnou IP, chybějící seznam povolených proxy nebo neplatnou konfiguraci. Podporuje privátní IPv4 (10/8, 172.16/12, 192.168/16 a 100.64/10). U jiného zařízení musí adresa odpovídat zdrojovému TCP spojení; nepoužívá k autorizaci `X-Forwarded-For`. Backend HTTP provoz s klíčem musí zůstat uvnitř již zabezpečeného VPN spojení; neotevírej port 11235 do internetu. Pokud firewall blokuje 11235, povol pouze zdrojovou IP proxy na zvolené VPN síti.

## 2. Přidej cestu do stávající HTTPS proxy

**Nginx / Nginx Proxy Manager**: příklad samostatného location bloku v existujícím HTTPS virtuálním hostu. Nahraď IP adresou Macu nebo `127.0.0.1`, pokud proxy běží přímo na Macu. Zachovej existující pravidla autentizace a omezení VPN přístupu i pro tuto cestu.

```nginx
location ^~ /app/v1/ {
    proxy_pass http://100.72.1.5:11235;
    proxy_http_version 1.1;
    proxy_set_header Host 100.72.1.5:11235;
    proxy_set_header Connection close;
    proxy_set_header X-App-Bridge-Key $http_x_app_bridge_key;
    proxy_set_header Origin $http_origin;
    proxy_set_header Authorization "";
    proxy_request_buffering on;
    proxy_cache off;
    proxy_buffering off;
    proxy_read_timeout 75s;
}
```

Zbytek konfigurace Studia na port 11234 neměň. Pokud je Studio v podadresáři, například `https://studio.example.com/mlx/`, změň pouze location na `/mlx/app/v1/` a proxy_pass na `http://100.72.1.5:11235/app/v1/` (tím se odstraní prefix `/mlx`, ale zachová API cesta). Klíč v hlavičce musí projít proxy; upstream Host musí být adresa listeneru s portem 11235. Proxy nesmí přesměrovat požadavek na jinou adresu ani ukládat odpovědi do cache.

Před načtením změn ověř konfiguraci postupem své proxy (u nativního Nginxu např. `nginx -t`). Pokud máš jinou proxy než Nginx, použij stejné směrování a hlavičky. Nevypínej existující přihlašování ani kontrolu VPN.

## 3. Připojení z LAN

1. Otevři svoji stávající HTTPS adresu Studia na zařízení v LAN/VPN.
2. Vyber **Pracovní prostor Macu**. Adresa App Bridge je předvyplněná stejnou HTTPS adresou včetně případného podadresáře.
3. Zadej samostatný klíč App Bridge a připoj se.

Pro diagnostiku očekávej bez klíče HTTP 401 na `https://studio.example.com/app/v1/capabilities` (nebo nejprve přihlašovací odpověď proxy). Se správným klíčem má následovat JSON s verzí a schopnostmi App Bridge. HTTP 403 značí nepovolený origin/Host; chyba připojení nebo 502 obvykle znamená, že proxy nedosáhne listeneru nebo její zdrojová IP není povolena. Při funkčním webovém připojení musí odpovědi obsahovat skutečný seznam konverzací z Macu.

**Omezení:** IPv4; přímý nešifrovaný web přes LAN (bez HTTPS proxy) není podporován. Automatické webové testy ověřují sestavení a klienta, ale skutečné naslouchání, routování přes VPN a nativní příkazy je nutné ověřit na Macu.
