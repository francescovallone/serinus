import { BracesFile, ClockIcon, CodeFile, CogIcon, RadioIcon, ShieldCheckIcon, TestTubeIcon } from "../home/icons";

export const plugins = [
	{
		title: 'OpenAPI',
		pub: 'https://pub.dev/packages/serinus_openapi',
		desc: 'Serve interactive Scalar or Swagger docs straight from your routes.',
		link: '/openapi/',
		slot: 'openapi',
		icon: BracesFile
	},
	{
		title: 'Database',
		pub: 'https://pub.dev/packages/serinus_loxia',
		desc: 'Wire PostgreSQL, Drift, Loxia, or any Dart driver with auto cleanup.',
		link: '/techniques/database',
		slot: 'database',
		icon: CodeFile
	},
	{
		title: 'Auth',
		pub: 'https://pub.dev/packages/serinus_frontier',
		desc: 'Protect routes with JWT, OIDC/JWKS, API keys, and role guards.',
		link: '/security/authentication',
		slot: 'authentication',
		icon: ShieldCheckIcon
	},
	{
		title: 'Background Tasks',
		pub: 'https://pub.dev/packages/serinus',
		desc: 'Run periodic workers with clean startup and shutdown hooks.',
		link: '/techniques/task_scheduling',
		slot: 'cron_jobs',
		icon: ClockIcon
	},
	{
		title: 'WebSockets',
		pub: 'https://pub.dev/packages/serinus',
		desc: 'Rooms, broadcasts, and auth guards for live two-way communication.',
		link: '/websockets/gateways',
		slot: 'websockets',
		icon: RadioIcon
	},
	{
		title: 'Testing',
		pub: 'https://pub.dev/packages/serinus_test',
		desc: 'Test your full API in milliseconds, in memory, with zero sockets.',
		link: '/recipes/testing',
		slot: 'testing',
		icon: TestTubeIcon
	},
	{
		title: 'Config',
		pub: 'https://pub.dev/packages/serinus_config',
		desc: 'Load .env files and validate environment variables at startup.',
		link: '/techniques/configuration',
		slot: 'configuration',
		icon: CogIcon
	},
]
