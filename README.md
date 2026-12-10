# BreezeWiki (fork with language support)

Fork of cadence's [BreezeWiki](https://gitdab.com/cadence/breezewiki), a lightweight,
privacy-respecting alternative frontend for Fandom/Wikia.

This fork adds **support for Fandom's non-English language wikis** (the ones using the
`wiki.fandom.com/es/wiki/...` pattern), which the original BreezeWiki doesn't handle.

## Changes from upstream

- **Language support (`/es/`, `/de/`, etc.):** routing, API calls and internal navigation keep
  the language prefix. Files: `lib/url-utils.rkt`, `src/dispatcher-tree.rkt`,
  `src/page-wiki.rkt`, `src/fandom-request.rkt`, `lib/tree-updater.rkt`.
- **Parameter inheritance across threads:** `lib/thread-utils.rkt` passes the parameterization
  on to the child thread (needed for the language to reach the fetch).
- **Browser User-Agent:** `src/fandom-request.rkt` uses a Firefox ESR User-Agent to get past
  Fandom's block on the `BreezeWiki/*` string. See the dedicated section below.
- **Custom 404 page:** `src/page-not-found.rkt` renders a 404 with the site template instead of
  a dump of the request.
- **Configuration:** `strict_proxy` and `feature_jsonp=false` enabled; UTF-8 locale in the
  container (needed for titles with accents).
- **Structure CSS served locally:** `src/application-globals.rkt` links a local
  `static/fandom-skin.css` instead of Fandom's `load.php` (blocked by Cloudflare from
  residential IPs). See the dedicated section below.
- **File namespace on language wikis (`Archivo:`, `File:`, `Datei:`...):**
  `src/dispatcher-tree.rkt` and `src/page-file.rkt` resolve file pages on wikis with a language
  prefix. Detection is universal (by the presence of `imageinfo` in the API response, not by a
  list of languages), and pages that aren't files (`Categoría:`, etc.) fall back to `page-wiki`.
- **Placeholder for broken gallery images:** `lib/tree-updater.rkt` replaces gallery links to
  missing images (which on Fandom lead to the file upload page, behind a login) with a clean
  placeholder, styled in `static/bw-custom.css` (the fork's own CSS, versioned).
- **Overlapping gallery captions:** in `wikia-gallery` galleries, Fandom centers the image
  inside the fixed-height `.thumb` by pushing `.gallery-image-wrapper` down with an inline
  `top`. BreezeWiki's `main.css` forces `.thumb { height:auto !important }`, so `.thumb`
  collapses without accounting for that `top`, leaving `.lightbox-caption` hidden under the
  image. `static/bw-custom.css` neutralizes the wrapper's `top` (`top:0 !important`).
- **Main page columns (LCS/RCS):** Fandom's main pages use the LCS column system
  (`main-page-tag-lcs-exploded`, `main-page-tag-rcs` classes), but `fandom-skin.css` doesn't
  include those rules, so the boxes stacked at full width. `static/fandom-mainpage.css` (Fandom's
  `ext.fandom.mainPageTag.css` module) provides them and lays out the columns.
- **Fallback favicon:** `src/data.rkt` detects when a wiki has no custom favicon (its
  `<link rel=icon>` points to an internal Fandom path, `/skins-ucp/...`, instead of an absolute
  URL) and falls back to BreezeWiki's own favicon instead of leaving the raw path (a 404).
- **Category block at the bottom of articles:** Fandom shows a "Categories" box at the end of
  every article, linking to each category, but BreezeWiki didn't request it from the API.
  `src/page-wiki.rkt` adds `categories` to the `prop` of the `parse` request (the same request
  it already makes, no extra traffic to Fandom), filters out hidden maintenance categories (as
  Fandom does) and links each one to its category page, keeping the language prefix. Styled in
  `static/bw-custom.css`.
- **Cloudflare-proof media proxy:** the `static.wikia.nocookie.net` CDN sits behind a Cloudflare
  challenge. `src/page-proxy.rkt` picks the request by host: for `*.wikia.nocookie.net`, the
  Firefox User-Agent with a full browser-like image request (see the User-Agent section); for
  `fandom.com`, the plain Firefox User-Agent. CSS responses going through the proxy (the wiki
  theme) get their `url()`s rewritten to `/proxy?dest=...`, and `lib/url-utils.rkt` treats any
  `wikia.nocookie.net` subdomain (`static.`, `vignette.`, `images.`) as Fandom, not only
  `static.`.
- **`strict_proxy` applied to article content:** `update-tree-wiki` can proxy images, but no page
  passed it the `strict_proxy` setting (a bug inherited from upstream), so thumbnails, galleries
  and infoboxes loaded straight from Wikia even with the option on. `page-wiki`,
  `page-category`, `page-file` and `page-wiki-offline` now pass it. With this and the previous
  fix, the visitor's browser never contacts Wikia: all media comes from the instance itself.
- **Home page search resolves the wiki name:** the "Wiki name" field needs the Fandom subdomain
  (`tombraider` for tombraider.fandom.com, whose wiki is actually called "Lara Croft Wiki"), and
  anything else used to end on a misleading 404. `src/page-global-search.rkt` now normalizes the
  input locally (lowercase, no diacritics, only subdomain characters, or the subdomain and
  language taken from a pasted Fandom URL), checks the wiki exists with the memoized
  `siteinfo-fetch` (no extra requests for valid wikis), and only when it doesn't, asks Fandom's
  community search for similar wikis and lists them. Suggestions are cached for 24 h and capped
  at 20 calls per minute.
- **YouTube videos on file pages:** Fandom stores YouTube videos as files with mime
  `video/youtube`, but the "file" is only the thumbnail and the video ID lives in the metadata,
  so the page showed a `<video>` that couldn't play. `src/page-file.rkt` now reads the
  `videoId` and embeds it from the Invidious instance set in the `invidious_url` option; when
  it's empty (the default), the thumbnail links to youtube.com and nothing from Google is
  embedded.
- **Search on language wikis:** the header search on `/<wiki>/<lang>/...` sent queries to the
  English wiki and dropped the language from result links. There's now a
  `/<wiki>/<lang>/search` route, the Fandom search provider uses the language for the API
  request and the links, and search suggestions keep it too. The home page search accepts
  language wiki URLs (`pokemon.fandom.com/es`).
- **Free JavaScript (LibreJS):** every script, including the inline one, carries GNU LibreJS
  license labels (`// @license <magnet> <id>` ... `// @license-end`): AGPL-3.0 for the project's
  own scripts, and Expat or Apache-2.0 for each library bundled in `static/preact.js` (preact,
  hooks and signals; htm). The core features work without JavaScript; scripts only add search
  suggestions, tabs and countdowns.

## Known limitations

- **`<createbox>` isn't rendered.** The MediaWiki InputBox extension that draws the "create
  topic" button on forums shows up as raw text. It isn't a bug in the fork: Fandom's own API
  returns the tag unexpanded (it looks just as broken on Fandom), and `<createbox>` is for
  *creating* pages anyway, which doesn't fit a read-only frontend.
- **Images on dead legacy domains.** Some old pages link images on Wikia domains that no longer
  exist (e.g. `images.wikia.com`, which returns 404). They are broken on Fandom too; the fork
  mirrors the source faithfully and doesn't try to "fix" content that is broken upstream.

## Running it

The `docker-compose.yml` uses the upstream image only as a **runtime** (Racket and its
libraries). The fork's code is bind-mounted over it: `src/`, `lib/`, `config.ini` and the whole
`static/` folder (styles, the labeled scripts, and the `fandom-skin.css` you generate below).
Mount `static/` as a folder rather than file by file: editors that save by replacing the file
break single-file bind mounts. Only `dist.rkt` and `breezewiki.rkt` come from the image.

Keep backups and other stray files out of `static/`: everything in it is served publicly.

Pin the image by digest (`image: quay.io/pussthecatorg/breezewiki@sha256:...`) instead of
`latest`: if upstream changes `dist.rkt` (for example, to load a page module this fork doesn't
have), a plain pull could stop the instance from starting or mix versions.

## Fandom skin CSS (`static/fandom-skin.css`)

This file is NOT included in the repository (it's CSS owned by Fandom, not covered by this
fork's license). The server serves it locally because Fandom blocks `load.php` from residential
IPs (Cloudflare).

To generate it, open this URL **in a browser** (to pass the Cloudflare challenge) and save the
result as `static/fandom-skin.css`:
`https://<wiki>.fandom.com/load.php?lang=es&modules=site.styles%7Cskin.fandomdesktop.styles%7Cext.fandom.PortableInfoboxFandomDesktop.css%7Cext.fandom.GlobalComponents.CommunityHeaderBackground.css%7Cext.fandom.photoGallery.gallery.css&only=styles&skin=fandomdesktop`

Then remove its internal `@import`s (they point to resources behind Cloudflare):

```bash
sed -i '/@import/d' static/fandom-skin.css
```

Finally, rewrite its `url()`s that point to the Wikia CDN so they go through the proxy. Without
this step, the visitor's browser requests those images straight from Wikia, bypassing
`strict_proxy`:

```bash
python3 - << 'EOF'
import re, urllib.parse
p = "static/fandom-skin.css"
c = open(p, encoding="utf-8").read()
rx = re.compile(r"url\(\s*['\"]?(https://[a-z0-9-]+\.wikia\.nocookie\.net/[^)'\"]*)['\"]?\s*\)")
c, n = rx.subn(lambda m: "url(/proxy?dest=" + urllib.parse.quote(m.group(1), safe="") + ")", c)
open(p, "w", encoding="utf-8").write(c)
print(n, "url()s rewritten")
EOF
```

The file is bind-mounted into the container (see `docker-compose.yml`) and linked from
`src/application-globals.rkt`. `static/bw-custom.css` (the fork's own styles, such as the
missing-image placeholder), on the other hand, IS versioned.

`static/fandom-mainpage.css` is versioned too (unlike the big skin): it's small, self-contained
and has no `@import`s. It only holds the main page column rules (LCS/RCS) and is generated from:
`https://<wiki>.fandom.com/load.php?lang=en&modules=ext.fandom.mainPageTag.css&only=styles&skin=fandomdesktop`

## User-Agent

`src/fandom-request.rkt` sets a Firefox User-Agent because Fandom returns 403 to any UA
containing "BreezeWiki". It deliberately uses an **ESR** (Extended Support Release) version,
released roughly once a year, so the string ages slowly and doesn't need touching every few
weeks. Fandom doesn't check the exact browser version (it only blocks UAs that look like bots),
so the risk of it going stale is low; if 403s ever come back, bumping it to a newer ESR is the
first thing to try.

The media proxy (`src/page-proxy.rkt`) reuses that User-Agent for the image CDN
(`*.wikia.nocookie.net`), but there Cloudflare expects the rest of a real Firefox image request
too. A Firefox UA alone gets a 403 challenge, so the proxy adds `Accept`, `Accept-Language`,
`Referer: https://www.fandom.com/` and `Sec-Fetch-Dest/Mode/Site`. The `Referer` is required, and
a generic Fandom one works as well as the wiki's own. A neutral, non-browser UA used to pass
too, but only from some egress IPs; the full Firefox request passes from all the ones tested.

## License

AGPLv3, like the original project ([cadence/breezewiki](https://gitdab.com/cadence/breezewiki)).
See [`LICENSE`](./LICENSE). Since it's AGPL, if you run a modified version as a
network-accessible service you must offer its source code to its users; this repository meets
that obligation. Unofficial fork, not affiliated with cadence or Fandom.
