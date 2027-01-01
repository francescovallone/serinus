# Changelog

## 0.1.0

- feat: added `Endpoint.head`/`Endpoint.options` and `ContractGroup.head`/`ContractGroup.options`, optional `schemaName`/`itemSchemaName` on `PayloadCodec` for reusable OpenAPI `$ref`s, and value equality (`==`/`hashCode`) on `ApiResponse` (`ApiOk`/`ApiErr`/`ApiFailure`) and `ContractProblem`.
- fix: rejected empty, `.`, and `..` path parameter values in `Endpoint.resolvePath()` to prevent client-side path traversal.
- fix: hardened `ContractProblem.fromHttp` and `ContractValidationIssue.fromJson` against non-conforming JSON field types, avoided duplicate `; charset=utf-8` in `ErrorCodec.json`, and added `headersAll`/`headerValues()` to `ContractTransportResponse` to preserve multi-value headers such as `Set-Cookie`.
