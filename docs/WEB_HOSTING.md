# Web hosting headers

The app's meta CSP in `web/index.html` cannot set `frame-ancestors`, because the
HTML specification ignores that directive in a `<meta>` tag. The hosting layer
must send it as an HTTP response header so ForeverNote cannot be embedded in a
frame, iframe, or object on another site.

## Netlify / Cloudflare Pages

`web/_headers` is copied into `build/web` and applies these headers to every
path:

```
/*
  Content-Security-Policy: frame-ancestors 'none'
  X-Frame-Options: DENY
  Referrer-Policy: strict-origin-when-cross-origin
  Permissions-Policy: camera=(), microphone=(), geolocation=()
```

## nginx

```nginx
add_header Content-Security-Policy "frame-ancestors 'none'" always;
add_header X-Frame-Options "DENY" always;
add_header Referrer-Policy "strict-origin-when-cross-origin" always;
add_header Permissions-Policy "camera=(), microphone=(), geolocation=()" always;
```

Keep the existing meta CSP in `web/index.html`. Multiple CSP policies are
intersected by browsers, so the HTTP header only needs `frame-ancestors` while
the meta tag carries the script, frame, worker, and Trusted Types policy.

## Verification

After deploying, confirm the response includes the header:

```bash
curl -sI https://your-host/ | grep -i -E 'content-security-policy|x-frame-options'
```
