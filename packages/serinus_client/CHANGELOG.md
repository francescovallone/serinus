# Changelog

## 0.1.0

- fix: aborted active `io.HttpClientRequest` and cancelled response streams on timeout in `IoContractTransport` to prevent socket leaks and unhandled async errors; normalized timeout errors to `TimeoutException` and used `headers.set` in `FetchContractTransport`.
- feat: added `credentials`, `mode`, and `redirect` Fetch options to `FetchContractTransport` and `maxResponseBytes` response size capping to `IoContractTransport`.
- fix: preserved `status` and `rawBody` on decode failures in `SerinusClient.call()` and merged default, dynamic, and per-request headers case-insensitively.
- fix: restricted `SerinusClient` `baseUrl` to `http`/`https`, added `closeTransport` option for sharing caller-supplied `ContractTransport` instances, fixed `scope('/api/v1')` + `'/'` trailing slashes and embedded `?` queries in `_buildUri`, and populated `headersAll` without corrupting multi-value `Set-Cookie` headers in `IoContractTransport` and `FetchContractTransport`.
