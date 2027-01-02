<script setup lang="ts">
  import { motion } from 'motion-v';
  import { scrollVariants } from '../actions/scroll_variants';
  import { CodeFile, LightningIcon, PuzzleIcon, RadioIcon, SettingsIcon, ShieldIcon } from './icons';

  const features: any[] = [
    {
      number: '01',
      title: 'Just Return Values',
      description: 'Return Maps, Lists, Models, Strings, Streams, or Files directly from handlers. Serinus handles serialization and status codes for you.',
      icon: LightningIcon,
      link: '/controllers',
    },
    {
      number: '02',
      title: 'Clear Request Pipeline',
      description: 'Add auth guards, body validation, middleware, interceptors, and consistent JSON error handling without cluttering your routes.',
      icon: SettingsIcon,
      link: '/how_it_works',
    },
    {
      number: '03',
      title: 'Real-Time Built In',
      description: 'Ship chat rooms, live dashboards, and streaming updates using first-class WebSockets and Server-Sent Events.',
      icon: RadioIcon,
      link: '/websockets/gateways',
    },
    {
      number: '04',
      title: 'Deploy Anywhere',
      description: 'Compile to a standalone native binary, scale across all CPU cores, test in memory with zero sockets, or target WebAssembly.',
      icon: PuzzleIcon,
      link: '/deployment/docker',
    },
    {
      number: '05',
      title: 'End-to-End Type Safety',
      description: 'Typed route params, validated JSON bodies, and shared pure-Dart API contracts between your backend and Flutter app.',
      icon: ShieldIcon,
      link: '/techniques/contracts',
    },
    {
      number: '06',
      title: 'Automatic OpenAPI Docs',
      description: 'Serve interactive Scalar or Swagger API documentation directly from your routes and contracts with one module import.',
      icon: CodeFile,
      link: '/openapi/',
    },
  ];
</script>

<template>
	<section class="py-32 relative grain">
      <div class="absolute top-20 left-10 text-[150px] font-display font-bold text-stroke opacity-5 select-none hidden lg:block">
        02
      </div>

      <div class="container mx-auto px-6">
        <div class="grid lg:grid-cols-12 gap-8 mb-20">
          <motion.div
            :variants="scrollVariants.slideLeft"
            initial="hidden"
            whileInView="visible"
            :inViewOptions="{ once: true, amount: 0.3 }"
            :transition="{ duration: 0.6 }"
            class="lg:col-span-4"
          >
            <span class="tag text-muted-foreground mb-4 block w-fit">Features</span>
            <div class="text-4xl md:text-5xl font-display font-bold leading-tight">
              Powerful
              <br />
              <span class="font-serif italic font-normal text-muted-foreground">by design</span>
            </div>
          </motion.div>
          
          <motion.div
            :variants="scrollVariants.slideRight"
            initial="hidden"
            whileInView="visible"
            :inViewOptions="{ once: true, amount: 0.3 }"
            :transition="{ duration: 0.6, delay: 0.2 }"
            class="lg:col-span-5 lg:col-start-7 flex items-end"
          >
            <p class="text-lg text-muted-foreground leading-relaxed">
              Designed to make backend development in Dart easy and enjoyable.
              Avoid unnecessary complexity. Focus on your application.
            </p>
          </motion.div>
        </div>

        <!-- Features Grid - Offset layout -->
        <div class="grid md:grid-cols-2 lg:grid-cols-3 gap-px bg-border">
        	<motion.a
        	  :key="feature.title"
        	  :href="feature.link"
        	  :variants="scrollVariants.scaleIn"
        	  initial="hidden"
        	  whileInView="visible"
        	  :inViewOptions="{ once: true, amount: 0.2 }"
        	  :transition="{ duration: 0.5, delay: index * 0.1 }"
        	  class="group bg-background p-8 hover:bg-card transition-colors relative block no-underline!"
			      v-for="(feature, index) in features"
        	>
            <!-- Number -->
        	  <span class="absolute top-4 right-4 font-mono text-xs text-muted-foreground/50">
        	    {{feature.number}}
        	  </span>
		  
        	  <motion.div 
        	    class="w-12 h-12 border-2 border-primary/30 flex items-center justify-center mb-6 group-hover:border-primary group-hover:bg-primary/10 transition-all"
        	    :whileHover="{ rotate: 5, scale: 1.05 }"
        	  >
         	    <component :is="feature.icon" class="w-5 h-5 text-primary" />
        	  </motion.div>
		  
        	  <div class="text-xl font-display font-semibold text-foreground mb-3 group-hover:text-primary transition-colors">
        	    {{feature.title}}	
        	  </div>
        	  <p class="text-sm text-muted-foreground leading-relaxed">
        	    {{feature.description}}
        	  </p>
        	</motion.a>
        </div>
      </div>
    </section>
</template>

<style scoped>
p {
	margin: 0 !important;
}
.results{
	line-height: 1rem;
}
ol {
	padding: 0;
}
</style>