![Serinus Banner](https://raw.githubusercontent.com/francescovallone/serinus/main/packages/serinus/assets/github-header.png)

[![codecov](https://codecov.io/gh/francescovallone/serinus/branch/main/graph/badge.svg?token=A2337C1XGG)](https://codecov.io/gh/francescovallone/serinus)
[![melos](https://img.shields.io/badge/maintained%20with-melos-f700ff.svg?style=flat-square)](https://github.com/invertase/melos)
![GitHub Actions Workflow Status](https://img.shields.io/github/actions/workflow/status/francescovallone/serinus/serinus_tests.yml?logo=dart&label=Tests)
[![Discord](https://img.shields.io/discord/1099781506978807919?logo=discord&logoColor=white)](https://discord.gg/FPwH2fEUVF)
[![CodeFactor](https://www.codefactor.io/repository/github/francescovallone/serinus/badge)](https://www.codefactor.io/repository/github/francescovallone/serinus)

# Serinus Lint

This package provides a set of linting rules and configurations for Serinus applications to ensure code quality and consistency across projects.

## Getting Started

Install the package as a dev dependency using the following command:

```bash
dart pub add dev:serinus_lint
```

Then, include the linting rules in your `analysis_options.yaml` file:

```yaml
include: package:serinus_lint/recommended.yaml
```

For published packages that require API documentation on public members, use:

```yaml
include: package:serinus_lint/package.yaml
```
