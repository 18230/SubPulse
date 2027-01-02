# SubPulse website

Single-page site (public/index.html, English + 简体中文 inline) served by a Cloudflare Worker (worker.js) at https://subpulse.geekicool.com, same setup as tapslate.geekicool.com.
/ serves English, /zh-Hans/ serves Chinese rendered server-side for SEO; also sitemap.xml and robots.txt.
The page switches to Chinese for zh browsers and remembers the language picker.

Deploy: cd website && npx wrangler deploy
(custom_domain in wrangler.toml creates the DNS record and certificate on the geekicool.com zone.)

Download buttons point to `/download/mac` and `/download/android`, which `worker.js` resolves dynamically via
GitHub's `releases/latest` API (cached 5 minutes at the edge) and 302-redirects to the latest `.dmg`/`.apk` asset
(falling back to the GitHub latest release page if the API is unreachable). The hero version badge and JSON-LD
`softwareVersion` are rewritten from the same cached release response, so you no longer need to edit version numbers
or file names on every release.

Edit text in src/i18n.py (en + zh-Hans) and layout in src/template.html, then run python3 src/build.py to regenerate public/index.html before deploying.
