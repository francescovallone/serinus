# `serinus generate`

Scaffolds modules, controllers, providers, or full feature resources (wiring them into your existing module automatically), or generates `ModelCodec` registrations for your JSON models.

## Scaffolding Resources

```bash
serinus generate module -n <name>
serinus generate controller -n <name>
serinus generate provider -n <name>
serinus generate resource -n <name>   # creates module + provider + controller together
```

### Flags

| Flag | Description |
| --- | --- |
| `-n`, `--name <name>` | **Required.** Dart identifier for the generated resource (e.g. `orders`). |
| `-f`, `--force` | Overwrite existing files if they already exist. |
| `--dry-run` | Preview which files and module edits would happen without writing to disk. |

## Generating Model Codecs (`serinus generate models`)

```bash
serinus generate models
```

If your project uses `build_runner` (for `json_serializable`, `freezed`, or `dart_mappable`), this runs `dart run build_runner build -d` first, then generates `lib/model_codecs.dart` exporting `final List<ModelCodec> <projectName>ModelCodecs`.

Pass the generated list into your root `Module` or `serinus.createApplication(...)`:

```dart
final app = serinus.createApplication(
  entrypoint: AppModule(),
  codecs: myAppModelCodecs,
);
```
