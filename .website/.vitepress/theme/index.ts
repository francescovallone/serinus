import DefaultTheme from 'vitepress/theme'
import './style.css'
import Layout from './layout.vue'
import { EnhanceAppContext } from 'vitepress'
import '@avesbox/canary/style.css'
import { setupCanaryTheme } from '@avesbox/canary'
import PlaygroundEmbed from '../../components/playground/PlaygroundEmbed.vue'

export default {
    extends: DefaultTheme,
    Layout,
    enhanceApp(ctx: EnhanceAppContext) {
        setupCanaryTheme(ctx.app)
        ctx.app.component('PlaygroundEmbed', PlaygroundEmbed)
        DefaultTheme?.enhanceApp?.(ctx)
    }
}