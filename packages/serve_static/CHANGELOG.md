# Changelog

## 3.0.0-dev.1

- refactor: extracted unified `buildStaticResponse(...)` helper in `static_asset.dart` and routed `StaticAsset` (memory), `FileSystemAssetStore` (disk), and `ObjectStorageAssetStore` through one shared RFC 9110 (`304`/`412`/`Range`/`HEAD`/`nosniff`/`Cache-Control`) response builder.
- feat: added per-path `cacheControlForPath` rules, precompressed `.br`/`.gz` sidecar negotiation (`precompressed: true` with `Content-Encoding` + `Vary: Accept-Encoding`), and HTML-only SPA fallback (`fallbackOnlyForHtml: true`) to `ServeStaticModule` and `ServeStaticController`.
- fix: added `CanonicalizingAssetStore` and re-enforced `exclude` and `dotfiles` policies against canonical symlink targets so internal symlinks inside `rootDirectory` cannot expose hidden or excluded files; opened resolved canonical paths directly and stripped Windows `\\?\` prefixes.
- fix: rejected Windows NTFS colon (`:`) and trailing dot/space path segments in `ServeStaticController._sanitizeRelativePath`, normalized leading `/` on `index`/`fallbackIndex`, switched `StaticAsset` default ETags to strong (`weak: false`) so RFC 9110 `If-Range`/`If-Match` succeed, and attached an `onError` handler in `ObjectStorageAssetStore._cancelUnusedStream`.
- fix: used `headObject` before `getObject` for conditional `304`/`412` revalidation in `ObjectStorageAssetStore`, avoided stale `_canonicalRoot` caching in `FileSystemAssetStore` for atomic symlink deploys, emitted `public, immutable` when `ServeStaticOptions(immutable: true)` omits `maxAge`, and registered explicit `HEAD` routes on `ServeStaticController`.

## 2.0.0

- Updated `serinus_serve_static` to be compatible with `serinus` version `2.x.x`.
- 

## 1.0.5

- Updated `serinus_serve_static` to be compatible with `serinus` version `1.x.x`.

## 1.0.4

- Fix the documentation link in pubspeck.yaml. #76 by mjablecnik.

## 1.0.3

- Updated `serinus_serve_static` to be compatible with `serinus` version `0.6`.

## 1.0.2

- Update dependencies.

## 1.0.1

- Update dependencies.

## 1.0.0

- Initial version
