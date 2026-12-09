#!/bin/sh
# Builds the web app into build/web with offline support: fills in the cache
# version and precache list in sw.js. BASE_HREF defaults to the GitHub Pages path.
set -eu
cd "$(dirname "$0")/.."

# CanvasKit is served from the build rather than a CDN so it can be cached.
flutter build web --release --no-web-resources-cdn --base-href "${BASE_HREF:-/two-dozen/}"
dart compile js -O2 --no-source-maps -o build/web/pool_worker.js lib/engine/bin/pool_worker.dart

cd build/web
rm -f pool_worker.js.deps
rm -f flutter_service_worker.js .last_build_id
touch .nojekyll

python3 - <<'PY'
import hashlib, json, os

skip_names = {'sw.js', '.nojekyll'}
files = []
for root, _, names in os.walk('.'):
    for name in names:
        path = os.path.relpath(os.path.join(root, name), '.').replace(os.sep, '/')
        if path in skip_names or path.endswith(('.map', '.symbols')):
            continue
        # Only the CanvasKit renderer is built: keep its two variants, skip the rest.
        if path.startswith('canvaskit/') and not (
            path.rsplit('/', 1)[0] in ('canvaskit', 'canvaskit/chromium') and name.startswith('canvaskit.')
        ):
            continue
        files.append(path)
files.sort(key=str.lower)

digest = hashlib.sha256()
for path in files:
    digest.update(path.encode())
    with open(path, 'rb') as f:
        digest.update(f.read())

with open('sw.js') as f:
    sw = f.read()
assert '__VERSION__' in sw and '__ASSETS__' in sw
sw = sw.replace('__VERSION__', digest.hexdigest()[:12]).replace('__ASSETS__', json.dumps(['./'] + files))
with open('sw.js', 'w') as f:
    f.write(sw)
print(f'sw.js: {len(files)} files, version {digest.hexdigest()[:12]}')
PY
