# Vasúti Forgalomirányító Szimulátor — WEBPROG Beadandó

## Hallgatói Adatok

- **Név:** Ballai Péter Lóránt
- **Neptun kód:** EYSEED
- **Szak / Képzés:** Programtervező informatikus BSc (ELTE IK)
- **Bemutató videó linkje (OneDrive):** [Videó megtekintése](https://...)
- **A futtatható program linkje (Vercel, Netlify, Firebase, stb.):** <https://...>

---

## Hallgatói Nyilatkozat és AI Használat

Kijelentem, hogy ez a megoldás a saját szellemi munkám. Nem másoltam és nem vettem át harmadik féltől származó kész kódrészleteket jogosulatlanul. Tudomásul veszem az ELTE HKR 377/A. § szerinti szabályzatot: a nem megengedett segítség igénybevétele vagy a másolat készítése fegyelmi eljárást és a tárgy automatikus elutasítását vonja maga után.

### AI Eszközök Használata

- [ ] A feladatot teljesen önállóan, AI segítség nélkül készítettem el.
- [x] Használtam mesterséges intelligenciát (pl. ChatGPT, GitHub Copilot) tanácsadóként.
  - *Részletezés:* A Claude-ot használtam ötletelésre, kódírásra és hibakeresésre.

Tudomásul veszem, hogy a személyes szóbeli kódvédésen a kód minden egyes sorát önállóan, segédeszköz nélkül meg kell tudnom magyarázni.

---

## Önellenőrző Lista (Checklist)

### Kezdőképernyő & Általános Funkciók

- [x] Játékosnév bekérése és validálása
- [x] 3 különböző nehézségi szintű pálya kiválasztása
- [x] Játékszabályzat és irányítás megtekintése
- [x] Pályánkénti dicsőséglista (helyi ranglista) localStorage-ban
- [x] Korábbi játékállás visszatöltése a főmenüből

### Játékmenet & Felület (Canvas)

- [x] Folyamatosan frissülő játékidő (stopper) kijelzése
- [x] Célba ért vonatok és hiba/késésszámláló dinamikus HUD-ja
- [x] Topológiai vágányhálózat és állomások kirajzolása Canvas 2D-ben
- [x] Váltók állítása bal egérgombbal (vizuális irányjelzéssel)
- [x] Vasúti fényjelzők (kétoptikás) szabad/tilos állítása bal kattintással
- [x] Szerelvények vészfékezése / feloldása jobb egérgombbal
- [x] Jobb egérgombos böngészőmenü letiltva a játéktéren

### Szimuláció, Logika & Hibakezelés

- [x] Menetrend szerinti automatikus vonatindítás eltérő sebességekkel
- [x] Vörös jelzőnél kötelező és automatikus megállás
- [x] Közelgő ütközés valós idejű vizuális figyelmeztetése (sárga/piros aura)
- [x] Vonatütközések azonnali detektálása és Game Over kezelése
- [x] Kisiklás kezelése helytelen váltóállás vagy nyitott vágányvég esetén
- [x] Helytelen célperonra futás büntetése
- [x] Játék végi győzelmi / vereségi értesítés egyedi modális ablakban (alert nélkül)

### Kódminőség & Architektúra

- [x] Szigorú "1 HTML + 1 CSS + 3 JS" moduláris struktúra (state, render, app)
- [x] Nincs `var` kulcsszó a teljes forráskódban
- [x] Nincsenek `getElementById`, `DOMContentLoaded`, `alert()` hívások
- [x] Tiszta Vanilla JS (nincs külső könyvtár vagy framework)
- [x] Játékállás mentése és visszatöltése localStorage segítségével
- [x] A 3-5 perces narrált bemutató videó feltöltve és megosztható OneDrive linken
- [x] Online deployment, a program elérhető valamilyen online platformon, ennek elérhetőségét feltüntettem itt a README.md file elején


---


## Backend (2. beadandó — full-stack bővítés)

### Architektúra

- `api/*.php` — JSON végpontok, minden fájl `declare(strict_types=1);` módban fut.
- `api/lib/` — közös modulok: `bootstrap.php` (munkamenet, fejlécek, hibakezelés), `http.php` (válaszok, JSON-olvasás, CSRF), `auth.php` (munkamenet és felhasználók), `storage.php` (zárolt JSON-tárolás), `validation.php` (bemenet-ellenőrzés), `saves.php` (tulajdonosi ellenőrzés).
- `data/` — felhasználók, ranglista és játékállások JSON-fájlokban. A fájlok `.json.php` végződésűek, és egy `exit` sorral kezdődnek, ezért a webszerver akkor sem adja ki a tartalmukat, ha az `.htaccess` nem érvényesül.
- A kliens (`js/app.js`) `fetch()` hívásokkal, oldalújratöltés nélkül kommunikál a szerverrel. A `js/state.js` változatlan, a `js/render.js` csak a fiókfelület kirajzolásával bővült.

### Végpontok

| Végpont | Metódus | Leírás | Státuszkódok |
| --- | --- | --- | --- |
| `api/session.php` | GET | Bejelentkezési állapot, jogosultságok, CSRF-token | 200 |
| `api/register.php` | POST | Új fiók létrehozása és belépés | 201, 400, 403, 409 |
| `api/login.php` | POST | Belépés `password_verify()`-vel | 200, 400, 401, 403 |
| `api/logout.php` | POST | Munkamenet lezárása | 200, 403 |
| `api/scoreboard.php?level=easy` | GET | Pályánkénti ranglista (hibátlan, majd leggyorsabb elöl) | 200, 400 |
| `api/scoreboard.php` | POST | Teljesítés beküldése (bejelentkezve) | 201, 400, 401, 403 |
| `api/state.php` | GET / POST / DELETE | A bejelentkezett diszpécser mentésének betöltése, mentése, törlése | 200, 201, 400, 401, 403, 404 |

### Biztonság

- `session_regenerate_id(true)` belépéskor, kijelentkezéskor `$_SESSION = [];` és `session_destroy();`.
- `password_hash(..., PASSWORD_DEFAULT)` és `password_verify()`, a jelszó sosem kerül tárolásra nyílt szövegként.
- Munkamenet-süti: `HttpOnly`, `SameSite=Lax`, HTTPS esetén `Secure`, az alkalmazás mappájára korlátozott útvonallal.
- CSRF-védelem: minden módosító kérés `X-CSRF-Token` fejlécet igényel, amelyet a `session.php` ad.
- Tulajdonosi ellenőrzés: a mentés a bejelentkezett felhasználó azonosítójához kötött, idegen mentés elérése 403-at ad.
- Bemenet-ellenőrzés típus és tartomány szerint (felhasználónév, pálya, idő, hibapont, teljes játékállás-szerkezet), a megjelenített nevek `htmlspecialchars(..., ENT_QUOTES, 'UTF-8')` védelmet kapnak.

### Futtatás és telepítés

- Helyben: `php -S localhost:8000 -t .` a projekt gyökeréből, majd `http://localhost:8000`.
- Tárhelyen: az egész mappát fel kell tölteni PHP 8.5-képes tárhelyre (pl. ELTE Caesar), HTTPS alatt. A `data/` mappának írhatónak kell lennie a webszerver számára (pl. `chmod 775 data`).
- Vendégként is lehet játszani: ilyenkor a mentés és az eredmények a böngésző `localStorage`-ában maradnak. Bejelentkezve a mentés a szerverre és a helyi tartalékba is megtörténik, az eredmény az online ranglistára kerül.
