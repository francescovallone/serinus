# `serinus create`

Creates a new Serinus project directory ready to run.

## Usage

```bash
serinus create <directory> [options]
```

## Options

| Flag | Default | Description |
| --- | --- | --- |
| `--project-name <name>` | Directory basename | Dart package name written to `pubspec.yaml`. |
| `--template <template>` | `base_application` | Starter template: `base_application`, `base_plugin`, or `saas`. |
| `--force` | `false` | Overwrite an existing directory. |

## Examples

```bash
# Standard Serinus backend
serinus create orders_api

# Reusable Serinus plugin package
serinus create serinus_redis --template base_plugin

# SaaS starter template
serinus create my_saas --template saas --project-name my_saas_api
```
