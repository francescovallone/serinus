<script setup lang="ts">
defineProps<{
  name:
    | 'building-blocks'
    | 'request-lifecycle'
    | 'module-graph'
    | 'app-lifecycle'
    | 'shared-contracts'
}>()
</script>

<template>
  <figure class="serinus-diagram" :aria-label="name">
    <!-- 1. Building Blocks -->
    <svg
      v-if="name === 'building-blocks'"
      viewBox="0 0 680 340"
      role="img"
      aria-label="Serinus core building blocks: AppModule imports UsersModule containing UsersController and UsersService"
    >
      <defs>
        <marker id="bb-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M 0 1.5 L 9 5 L 0 8.5 z" class="arrow-head" />
        </marker>
        <marker id="bb-arrow-primary" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M 0 1.5 L 9 5 L 0 8.5 z" class="arrow-head-primary" />
        </marker>
      </defs>

      <!-- AppModule -->
      <rect x="240" y="16" width="280" height="62" rx="4" class="box-primary" />
      <text x="380" y="42" class="title-primary">AppModule</text>
      <text x="380" y="62" class="sub-primary">Root module · wires features together</text>

      <!-- imports arrow -->
      <line x1="380" y1="78" x2="380" y2="118" class="line" marker-end="url(#bb-arrow)" />
      <text x="392" y="103" class="edge-label-left">imports</text>

      <!-- UsersModule container -->
      <rect x="200" y="122" width="360" height="202" rx="6" class="box-dashed" />
      <rect x="216" y="134" width="114" height="22" rx="3" class="badge-bg" />
      <text x="273" y="149" class="badge-text">UsersModule</text>

      <!-- Incoming HTTP Request -->
      <rect x="16" y="178" width="134" height="44" rx="4" class="box-accent" />
      <text x="83" y="205" class="title-accent">HTTP Request</text>
      <line x1="150" y1="200" x2="226" y2="200" class="line-primary" marker-end="url(#bb-arrow-primary)" />

      <!-- UsersController -->
      <rect x="232" y="170" width="296" height="58" rx="4" class="box" />
      <text x="380" y="195" class="title">UsersController</text>
      <text x="380" y="214" class="sub">Routes, params &amp; HTTP responses</text>

      <!-- inject() arrow -->
      <line x1="380" y1="228" x2="380" y2="254" class="line" marker-end="url(#bb-arrow)" />
      <text x="392" y="245" class="edge-label-left">inject()</text>

      <!-- UsersService -->
      <rect x="232" y="258" width="296" height="52" rx="4" class="box" />
      <text x="380" y="281" class="title">UsersService</text>
      <text x="380" y="299" class="sub">Plain Dart class · business logic &amp; data</text>
    </svg>

    <!-- 2. Request Lifecycle -->
    <svg
      v-else-if="name === 'request-lifecycle'"
      viewBox="0 0 680 500"
      role="img"
      aria-label="Serinus request lifecycle pipeline from incoming HTTP request through middlewares, guards, body decoding, interceptors, handler, response encoding, and exception filters"
    >
      <defs>
        <marker id="rl-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
          <path d="M 0 1.5 L 9 5 L 0 8.5 z" class="arrow-head" />
        </marker>
        <marker id="rl-arrow-err" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
          <path d="M 0 1.5 L 9 5 L 0 8.5 z" class="arrow-head-err" />
        </marker>
      </defs>

      <!-- Incoming pill -->
      <rect x="115" y="10" width="230" height="34" rx="17" class="box-primary" />
      <text x="230" y="32" class="title-primary">Incoming HTTP Request</text>
      <line x1="230" y1="44" x2="230" y2="58" class="line" marker-end="url(#rl-arrow)" />

      <!-- Step 1 -->
      <rect x="30" y="62" width="400" height="46" rx="4" class="box" />
      <text x="48" y="82" class="step-num">01</text>
      <text x="76" y="82" class="title-left">Middlewares</text>
      <text x="76" y="98" class="sub-left">Logging, CORS, compression, sessions, timing</text>
      <line x1="230" y1="108" x2="230" y2="120" class="line" marker-end="url(#rl-arrow)" />

      <!-- Step 2 -->
      <rect x="30" y="124" width="400" height="46" rx="4" class="box" />
      <text x="48" y="144" class="step-num">02</text>
      <text x="76" y="144" class="title-left">Guards</text>
      <text x="76" y="160" class="sub-left">Auth &amp; permissions (runs before body decoding)</text>
      <line x1="230" y1="170" x2="230" y2="182" class="line" marker-end="url(#rl-arrow)" />

      <!-- Step 3 -->
      <rect x="30" y="186" width="400" height="46" rx="4" class="box" />
      <text x="48" y="206" class="step-num">03</text>
      <text x="76" y="206" class="title-left">Body Decoding &amp; Validation</text>
      <text x="76" y="222" class="sub-left">Parses JSON / forms and runs validators</text>
      <line x1="230" y1="232" x2="230" y2="244" class="line" marker-end="url(#rl-arrow)" />

      <!-- Step 4 -->
      <rect x="30" y="248" width="400" height="46" rx="4" class="box" />
      <text x="48" y="268" class="step-num">04</text>
      <text x="76" y="268" class="title-left">Interceptors</text>
      <text x="76" y="284" class="sub-left">Wraps raw handler return value before encoding</text>
      <line x1="230" y1="294" x2="230" y2="306" class="line" marker-end="url(#rl-arrow)" />

      <!-- Step 5 -->
      <rect x="30" y="310" width="400" height="46" rx="4" class="box-accent" />
      <text x="48" y="330" class="step-num-accent">05</text>
      <text x="76" y="330" class="title-left">Route Handler</text>
      <text x="76" y="346" class="sub-left">Your controller method runs and returns a value</text>
      <line x1="230" y1="356" x2="230" y2="368" class="line" marker-end="url(#rl-arrow)" />

      <!-- Step 6 -->
      <rect x="30" y="372" width="400" height="46" rx="4" class="box" />
      <text x="48" y="392" class="step-num">06</text>
      <text x="76" y="392" class="title-left">Response Encoding</text>
      <text x="76" y="408" class="sub-left">Serializes Map, List, Model, or String into Response</text>
      <line x1="230" y1="418" x2="230" y2="446" class="line" marker-end="url(#rl-arrow)" />

      <!-- Outgoing pill -->
      <rect x="115" y="450" width="230" height="36" rx="18" class="box-accent" />
      <text x="230" y="473" class="title">Outgoing HTTP Response</text>

      <!-- Error rail from steps 1-6 -->
      <path d="M 430 85 L 456 85 M 430 147 L 456 147 M 430 209 L 456 209 M 430 271 L 456 271 M 430 333 L 456 333 M 430 395 L 456 395" class="line-err-dashed" />
      <line x1="456" y1="85" x2="456" y2="395" class="line-err-dashed" />
      <line x1="456" y1="240" x2="480" y2="240" class="line-err" marker-end="url(#rl-arrow-err)" />

      <!-- Exception Filters box -->
      <rect x="484" y="192" width="176" height="96" rx="4" class="box-err" />
      <text x="572" y="214" class="badge-err">ON THROWN ERROR</text>
      <text x="572" y="238" class="title-err">Exception Filters</text>
      <text x="572" y="257" class="sub">Formats consistent</text>
      <text x="572" y="272" class="sub">JSON error response</text>

      <!-- Error return arrow to Outgoing HTTP Response -->
      <path d="M 572 288 L 572 468 L 350 468" class="line-err" fill="none" marker-end="url(#rl-arrow-err)" />
    </svg>

    <!-- 3. Module Graph -->
    <svg
      v-else-if="name === 'module-graph'"
      viewBox="0 0 680 286"
      role="img"
      aria-label="Module dependency graph: AppModule imports UsersModule and BillingModule, both sharing global DatabaseModule"
    >
      <defs>
        <marker id="mg-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M 0 1.5 L 9 5 L 0 8.5 z" class="arrow-head" />
        </marker>
      </defs>

      <!-- AppModule -->
      <rect x="235" y="16" width="210" height="54" rx="4" class="box-primary" />
      <text x="340" y="40" class="title-primary">AppModule</text>
      <text x="340" y="57" class="sub-primary">Root module</text>

      <!-- Branches to UsersModule and BillingModule -->
      <path d="M 290 70 L 290 92 L 170 92 L 170 112" class="line" fill="none" marker-end="url(#mg-arrow)" />
      <path d="M 390 70 L 390 92 L 510 92 L 510 112" class="line" fill="none" marker-end="url(#mg-arrow)" />

      <!-- UsersModule -->
      <rect x="55" y="116" width="230" height="58" rx="4" class="box" />
      <text x="170" y="141" class="title">UsersModule</text>
      <text x="170" y="160" class="sub">UsersController · UsersService</text>

      <!-- BillingModule -->
      <rect x="395" y="116" width="230" height="58" rx="4" class="box" />
      <text x="510" y="141" class="title">BillingModule</text>
      <text x="510" y="160" class="sub">BillingController · BillingService</text>

      <!-- Branches down to DatabaseModule -->
      <path d="M 170 174 L 170 196 L 285 196 L 285 212" class="line-dashed" fill="none" marker-end="url(#mg-arrow)" />
      <path d="M 510 174 L 510 196 L 395 196 L 395 212" class="line-dashed" fill="none" marker-end="url(#mg-arrow)" />

      <!-- DatabaseModule (global) -->
      <rect x="175" y="216" width="330" height="56" rx="4" class="box-dashed" />
      <text x="340" y="241" class="title">DatabaseModule <tspan class="badge-inline">(isGlobal: true)</tspan></text>
      <text x="340" y="259" class="sub">Available everywhere without re-importing</text>
    </svg>

    <!-- 4. Application Lifecycle -->
    <svg
      v-else-if="name === 'app-lifecycle'"
      viewBox="0 0 680 330"
      role="img"
      aria-label="Serinus application startup, running, and graceful shutdown lifecycle"
    >
      <defs>
        <marker id="al-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
          <path d="M 0 1.5 L 9 5 L 0 8.5 z" class="arrow-head" />
        </marker>
        <marker id="al-arrow-primary" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">
          <path d="M 0 1.5 L 9 5 L 0 8.5 z" class="arrow-head-primary" />
        </marker>
      </defs>

      <!-- Row 1 label -->
      <text x="20" y="22" class="section-label">STARTUP · app.serve()</text>

      <!-- Startup 1 -->
      <rect x="20" y="34" width="194" height="64" rx="4" class="box" />
      <text x="34" y="56" class="step-num">01</text>
      <text x="58" y="56" class="title-left-sm">OnApplicationInit</text>
      <text x="34" y="76" class="sub-left">All providers instantiated</text>
      <text x="34" y="90" class="sub-left">in DI container</text>
      <line x1="214" y1="66" x2="238" y2="66" class="line" marker-end="url(#al-arrow)" />

      <!-- Startup 2 -->
      <rect x="242" y="34" width="196" height="64" rx="4" class="box" />
      <text x="256" y="56" class="step-num">02</text>
      <text x="280" y="56" class="title-left-sm">OnApplicationBootstrap</text>
      <text x="256" y="76" class="sub-left">Routes &amp; modules compiled</text>
      <text x="256" y="90" class="sub-left">before opening port</text>
      <line x1="438" y1="66" x2="462" y2="66" class="line" marker-end="url(#al-arrow)" />

      <!-- Startup 3 -->
      <rect x="466" y="34" width="194" height="64" rx="4" class="box" />
      <text x="480" y="56" class="step-num">03</text>
      <text x="504" y="56" class="title-left-sm">OnApplicationReady</text>
      <text x="480" y="76" class="sub-left">HTTP server bound &amp;</text>
      <text x="480" y="90" class="sub-left">accepting connections</text>

      <!-- Connector down to Running -->
      <path d="M 563 98 L 563 120 L 340 120 L 340 138" class="line-primary" fill="none" marker-end="url(#al-arrow-primary)" />

      <!-- Row 2: Running -->
      <rect x="170" y="142" width="340" height="42" rx="21" class="box-primary" />
      <text x="340" y="168" class="title-primary">Serving HTTP Requests</text>

      <!-- Connector down to Shutdown -->
      <path d="M 340 184 L 340 202 L 117 202 L 117 238" class="line" fill="none" marker-end="url(#al-arrow)" />

      <!-- Row 3 label -->
      <text x="20" y="230" class="section-label">GRACEFUL SHUTDOWN</text>

      <!-- Shutdown Trigger -->
      <rect x="20" y="242" width="194" height="64" rx="4" class="box-err" />
      <text x="117" y="268" class="title-err">app.close()</text>
      <text x="117" y="287" class="sub">or SIGINT / SIGTERM</text>
      <line x1="214" y1="274" x2="238" y2="274" class="line" marker-end="url(#al-arrow)" />

      <!-- Shutdown 4 -->
      <rect x="242" y="242" width="196" height="64" rx="4" class="box" />
      <text x="256" y="264" class="step-num">04</text>
      <text x="280" y="264" class="title-left-sm">OnApplicationShutdown</text>
      <text x="256" y="284" class="sub-left">Runs in reverse</text>
      <text x="256" y="298" class="sub-left">initialization order</text>
      <line x1="438" y1="274" x2="462" y2="274" class="line" marker-end="url(#al-arrow)" />

      <!-- Shutdown 5 -->
      <rect x="466" y="242" width="194" height="64" rx="4" class="box" />
      <text x="480" y="264" class="step-num">05</text>
      <text x="504" y="264" class="title-left-sm">Disposable / onDispose</text>
      <text x="480" y="284" class="sub-left">Closes DB pools &amp;</text>
      <text x="480" y="298" class="sub-left">exits cleanly</text>
    </svg>

    <!-- 5. Shared Contracts -->
    <svg
      v-else-if="name === 'shared-contracts'"
      viewBox="0 0 680 232"
      role="img"
      aria-label="Shared Dart contract package implemented by Serinus Server and called by Flutter or Dart Client"
    >
      <defs>
        <marker id="sc-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M 0 1.5 L 9 5 L 0 8.5 z" class="arrow-head-primary" />
        </marker>
      </defs>

      <!-- Shared Contract package -->
      <rect x="165" y="14" width="350" height="64" rx="4" class="box-primary" />
      <text x="340" y="40" class="title-primary">packages/my_api_contract</text>
      <text x="340" y="60" class="sub-primary">serinus_contract · Pure Dart DTOs &amp; Endpoints</text>

      <!-- Branch Left -->
      <path d="M 270 78 L 270 106 L 165 106 L 165 138" class="line-primary" fill="none" marker-end="url(#sc-arrow)" />
      <text x="155" y="124" class="edge-label-right">implements</text>

      <!-- Branch Right -->
      <path d="M 410 78 L 410 106 L 515 106 L 515 138" class="line-primary" fill="none" marker-end="url(#sc-arrow)" />
      <text x="525" y="124" class="edge-label-left">calls</text>

      <!-- Serinus Server -->
      <rect x="35" y="142" width="260" height="72" rx="4" class="box" />
      <text x="165" y="168" class="title">Serinus Server</text>
      <text x="165" y="187" class="sub">implement(UsersContract.getById, ...)</text>
      <text x="165" y="203" class="sub">Typed handlers + OpenAPI spec</text>

      <!-- Flutter / Dart Client -->
      <rect x="385" y="142" width="260" height="72" rx="4" class="box" />
      <text x="515" y="168" class="title">Flutter / Dart Client</text>
      <text x="515" y="187" class="sub">client.call(UsersContract.getById, ...)</text>
      <text x="515" y="203" class="sub">serinus_client · VM, Mobile, Web &amp; WASM</text>
    </svg>
  </figure>
</template>

<style scoped>
.serinus-diagram {
  margin: 1.5rem 0;
  padding: 1.25rem;
  background-color: hsl(var(--card));
  border: 2px solid hsl(var(--border));
  overflow-x: auto;
}

.serinus-diagram svg {
  display: block;
  width: 100%;
  max-width: 680px;
  height: auto;
  margin: 0 auto;
}

.box {
  fill: hsl(var(--background));
  stroke: hsl(var(--border));
  stroke-width: 1.75;
}

.box-primary {
  fill: hsl(var(--primary));
  stroke: hsl(var(--primary));
  stroke-width: 1.75;
}

.box-accent {
  fill: hsla(var(--primary), 0.14);
  stroke: hsl(var(--primary));
  stroke-width: 1.75;
}

.box-dashed {
  fill: hsla(var(--primary), 0.05);
  stroke: hsl(var(--primary));
  stroke-width: 1.5;
  stroke-dasharray: 6 4;
}

.box-err {
  fill: hsla(var(--destructive), 0.1);
  stroke: hsl(var(--destructive));
  stroke-width: 1.5;
}

.badge-bg {
  fill: hsla(var(--primary), 0.18);
  stroke: hsl(var(--primary));
  stroke-width: 1;
}

.badge-text {
  fill: hsl(var(--primary-ink));
  font-family: var(--font-mono);
  font-size: 11px;
  font-weight: 700;
  text-anchor: middle;
}

.badge-inline {
  fill: hsl(var(--primary-ink));
  font-family: var(--font-mono);
  font-size: 12px;
  font-weight: 600;
}

.badge-err {
  fill: hsl(var(--destructive));
  font-family: var(--font-mono);
  font-size: 10px;
  font-weight: 700;
  letter-spacing: 0.06em;
  text-anchor: middle;
}

.section-label {
  fill: hsl(var(--muted-foreground));
  font-family: var(--font-mono);
  font-size: 11px;
  font-weight: 700;
  letter-spacing: 0.06em;
}

.title,
.title-accent {
  fill: hsl(var(--foreground));
  font-family: var(--font-display);
  font-size: 14px;
  font-weight: 700;
  text-anchor: middle;
}

.title-primary {
  fill: hsl(var(--primary-foreground));
  font-family: var(--font-display);
  font-size: 14px;
  font-weight: 700;
  text-anchor: middle;
}

.title-err {
  fill: hsl(var(--destructive));
  font-family: var(--font-display);
  font-size: 14px;
  font-weight: 700;
  text-anchor: middle;
}

.title-left {
  fill: hsl(var(--foreground));
  font-family: var(--font-display);
  font-size: 13.5px;
  font-weight: 700;
  text-anchor: start;
}

.title-left-sm {
  fill: hsl(var(--foreground));
  font-family: var(--font-display);
  font-size: 12px;
  font-weight: 700;
  text-anchor: start;
}

.sub {
  fill: hsl(var(--muted-foreground));
  font-family: var(--font-mono);
  font-size: 11px;
  text-anchor: middle;
}

.sub-primary {
  fill: hsl(var(--primary-foreground));
  opacity: 0.82;
  font-family: var(--font-mono);
  font-size: 11px;
  text-anchor: middle;
}

.sub-left {
  fill: hsl(var(--muted-foreground));
  font-family: var(--font-mono);
  font-size: 10.5px;
  text-anchor: start;
}

.step-num,
.step-num-accent {
  fill: hsl(var(--primary-ink));
  font-family: var(--font-mono);
  font-size: 11px;
  font-weight: 700;
  text-anchor: start;
}

.edge-label-left {
  fill: hsl(var(--muted-foreground));
  font-family: var(--font-mono);
  font-size: 11px;
  text-anchor: start;
}

.edge-label-right {
  fill: hsl(var(--muted-foreground));
  font-family: var(--font-mono);
  font-size: 11px;
  text-anchor: end;
}

.line {
  stroke: hsl(var(--muted-foreground));
  stroke-width: 1.75;
}

.line-dashed {
  stroke: hsl(var(--muted-foreground));
  stroke-width: 1.5;
  stroke-dasharray: 5 4;
}

.line-primary {
  stroke: hsl(var(--primary));
  stroke-width: 2;
}

.line-err {
  stroke: hsl(var(--destructive));
  stroke-width: 1.75;
}

.line-err-dashed {
  stroke: hsl(var(--destructive));
  stroke-width: 1.25;
  stroke-dasharray: 4 3;
  opacity: 0.7;
}

.arrow-head {
  fill: hsl(var(--muted-foreground));
}

.arrow-head-primary {
  fill: hsl(var(--primary));
}

.arrow-head-err {
  fill: hsl(var(--destructive));
}
</style>
