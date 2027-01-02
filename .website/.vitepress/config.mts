import { defineConfig } from 'vitepress'
import Tailwind from '@tailwindcss/vite'
import { serinusNocturneTheme, serinusParchmentTheme } from './theme/serinus-parchment'
import { serinusTypes } from './serinus-types'
import { canaryTransformer } from '@avesbox/canary'
import llmstxt from 'vitepress-plugin-llms'

const description = "A modular backend framework for Dart. Build structured, testable APIs with Modules, Controllers, Dependency Injection, and zero code generation."

export default defineConfig({
  title: "Serinus",
  titleTemplate: ':title - Serinus | The backend Flutter deserves',
  description,
  head: [
    [
      'link',
      {
        rel: 'preconnect',
        href: 'https://fonts.googleapis.com'
      }
    ],
    [
      'link',
      {
        rel: 'preconnect',
        href: 'https://fonts.gstatic.com',
        crossorigin: ''
      }
    ],
    [
      'link',
      {
        rel: 'stylesheet',
        href: 'https://fonts.googleapis.com/css2?family=Space+Grotesk:wght@500;600;700&family=Space+Mono:wght@400;700&display=swap'
      }
    ],
    [
      'link',
      {
        rel: 'icon',
        type: 'image/x-icon',
        href: '/serinus-logo.ico'
      }
    ],
    [
      'link',
      {
        rel: 'shortcut icon',
        href: '/serinus-logo.ico'
      }
    ],
    [
      'meta',
      {
        name: 'viewport',
        content: 'width=device-width,initial-scale=1,user-scalable=no'
      }
    ],
    [
      'meta',
      {
        property: 'og:image',
        content: 'https://serinus.app/cover.jpg'
      }
    ],
    [
      'meta',
      {
        property: 'og:image:width',
        content: '1344'
      }
    ],
    [
      'meta',
      {
        property: 'og:image:height',
        content: '756'
      }
    ],
    [
      'meta',
      {
        property: 'twitter:card',
        content: 'summary_large_image'
      }
    ],
    [
      'meta',
      {
        property: 'twitter:image',
        content: 'https://serinus.app/cover.jpg'
      }
    ],
    [
      'meta',
      {
        property: 'og:title',
        content: 'Serinus - The backend Flutter deserves'
      }
    ],
    [
      'meta',
      {
        property: 'og:description',
        content: description
      }
    ],
    [
      'meta',
      {
        property: 'keywords',
        content: 'serinus, serinus v3, dart serinus, serinus framework, serinus dart framework, serinus backend, serinus backend framework, dart backend framework, dart backend, flutter backend, flutter backend framework'
      }
    ],
    [
      'link',
      {
        rel: 'canonical',
        href: 'https://serinus.app'
      }
    ]
  ],
  markdown: {
    image: {
      lazyLoading: true
    },
    theme: {
      light: {
        ...serinusParchmentTheme,
        type: "light"
      },
      dark: {
        ...serinusNocturneTheme,
        type: "dark"
      }
    },
  },
  sitemap: {
    hostname: 'https://serinus.app',
  },
  lastUpdated: true,
  appearance: {
    initialValue: undefined,
  },
  ignoreDeadLinks: true,
  themeConfig: {
    logo: '/serinus-logo.png',
    search: {
      provider: 'local',
      options: {
        translations: {
          button: {
            buttonText: 'Search docs...',
          }
        }
      }
    },
    siteTitle: false,
    nav: [
      {
        text: 'Docs',
        link: '/introduction'
      },
      {
        text: 'Playground',
        link: '/playground'
      },
      {
        text: 'Migrations',
        items: [
          { text: '2.x to 3.0', link: '/migrations/2_to_3' },
          { text: '1.x to 2.x', link: '/migrations/1_to_2' },
          { text: 'Flatten module scopes', link: '/migrations/flatten_scopes' },
        ]
      },
      {
        text: 'Blog',
        link: '/blog/'
      },
    ],
    sidebar: [
      {
        text: 'Get Started',
        items: [
          { text: 'Introduction', link: '/introduction' },
          { text: 'Quick Start', link: '/quick_start' },
          { text: 'How Serinus Works', link: '/how_it_works' },
          { text: 'Build Your First API', link: '/first_api' },
        ]
      },
      {
        text: 'Essentials',
        items: [
          { text: 'Controllers & Routing', link: '/controllers' },
          { text: 'Providers & Services', link: '/providers' },
          { text: 'Modules', link: '/modules' },
          { text: 'Validation & Pipes', link: '/pipes' },
          { text: 'Error Handling', link: '/exception_filters' },
          { text: 'Middlewares', link: '/middlewares' },
          { text: 'Guards', link: '/guards' },
          { text: 'Interceptors', link: '/interceptors' },
        ]
      },
      {
        text: 'Fundamentals',
        collapsed: true,
        items: [
          { text: 'Advanced Routing', link: '/routes' },
          { text: 'Advanced DI & Scopes', link: '/fundamentals/dependency_injection' },
          { text: 'Application Lifecycle', link: '/fundamentals/lifecycle' },
          { text: 'Metadata & Context Keys', link: '/metadata' },
          { text: 'Codecs & Serialization', link: '/techniques/model_provider' },
          { text: 'Minimal Application', link: '/recipes/minimal_application' },
          { text: 'Legacy Hooks (v2)', link: '/hooks' },
        ]
      },
      {
        text: 'Data & Config',
        collapsed: true,
        items: [
          { text: 'Configuration', link: '/techniques/configuration' },
          { text: 'Database', link: '/techniques/database' },
          { text: 'File Upload & Storage', link: '/techniques/file_upload' },
          { text: 'Session', link: '/techniques/session' },
        ]
      },
      {
        text: 'API & Realtime',
        collapsed: true,
        items: [
          { text: 'Shared Contracts & Client', link: '/techniques/contracts' },
          { text: 'OpenAPI', link: '/openapi/' },
          { text: 'OpenAPI Renderer', link: '/openapi/renderer' },
          { text: 'OpenAPI Advanced Usage', link: '/openapi/advanced_usage' },
          { text: 'Versioning', link: '/techniques/versioning' },
          { text: 'Global Prefix', link: '/techniques/global_prefix' },
          { text: 'Server-Sent Events', link: '/techniques/sse' },
          { text: 'WebSocket Gateways', link: '/websockets/gateways' },
          { text: 'WebSocket Pipes', link: '/websockets/pipes' },
          { text: 'WebSocket Exceptions', link: '/websockets/exception_filters' },
          { text: 'Microservices', link: '/microservices/' },
          { text: 'gRPC & Connect', link: '/microservices/grpc' },
        ]
      },
      {
        text: 'Security',
        base: '/security/',
        collapsed: true,
        items: [
          { text: 'Authentication', link: 'authentication' },
          { text: 'CORS', link: 'cors' },
          { text: 'CSRF', link: 'csrf' },
          { text: 'Rate Limiting', link: 'rate_limiting' },
          { text: 'Body Size', link: 'body_size' },
        ]
      },
      {
        text: 'Production & Testing',
        collapsed: true,
        items: [
          { text: 'Testing', link: '/recipes/testing' },
          { text: 'Logging & Tracing', link: '/techniques/logging' },
          { text: 'Health Checks', link: '/recipes/health_checks' },
          { text: 'Compression', link: '/techniques/compression' },
          { text: 'Serve Static Files', link: '/techniques/serve_static' },
          { text: 'Model View Controller', link: '/techniques/mvc' },
          { text: 'Request Cancellation', link: '/techniques/request_events' },
          { text: 'Clustering & Engines', link: '/techniques/clustering' },
          { text: 'Task Scheduling', link: '/techniques/task_scheduling' },
        ]
      },
      {
        text: 'Deployment',
        base: '/deployment/',
        collapsed: true,
        items: [
          { text: 'Docker', link: 'docker' },
          { text: 'VPS', link: 'vps' },
          { text: 'Cloud Run', link: 'cloud_run' },
        ]
      },
      {
        text: 'CLI',
        base: '/cli/',
        collapsed: true,
        items: [
          { text: 'Overview', link: '/' },
          { text: 'Create', link: 'create' },
          { text: 'Generate', link: 'generate' },
          { text: 'Run', link: 'run' },
          { text: 'Build', link: 'build' },
          { text: 'Deploy', link: 'deploy' },
          { text: 'Agents', link: 'agents' },
        ]
      },
      {
        text: 'Comparisons',
        base: '/comparisons/',
        collapsed: true,
        items: [
          { text: 'Dart Frog', link: 'dart_frog' },
          { text: 'Shelf', link: 'shelf' },
        ]
      },
      {
        text: 'Migrations',
        base: '/migrations/',
        collapsed: true,
        items: [
          { text: '2.x to 3.0', link: '2_to_3' },
          { text: '1.x to 2.x', link: '1_to_2' },
          { text: 'Flatten module scopes', link: 'flatten_scopes' },
        ]
      },
      {
        items: [
          { text: 'Support Us', link: '/support' }
        ]
      }
    ],
    socialLinks: [
      { icon: 'github', link: 'https://github.com/francescovallone/serinus' },
      { icon: 'x', link: 'https://x.com/francescovll' },
      { icon: 'discord', link: 'https://discord.gg/zydgnJ3ksJ' }
    ],
  },
  cleanUrls: true,
  vite: {
    plugins: [
      Tailwind(),
      process.env.NODE_ENV ? llmstxt({
        ignoreFiles: [
          'blog/*',
          'index.md',
          'playground.md',
          'public/*',
          'plugins/*',
          'next/*'
        ],
        domain: 'https://serinus.app'
      }) : undefined
    ]
  }
})
