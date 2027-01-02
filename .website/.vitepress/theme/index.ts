import DefaultTheme from 'vitepress/theme'
import './style.css'
import Layout from './layout.vue'
import { EnhanceAppContext } from 'vitepress'
import '@avesbox/canary/style.css'
import { setupCanaryTheme } from '@avesbox/canary'
import PlaygroundEmbed from '../../components/playground/PlaygroundEmbed.vue'
import DocDiagram from '../../components/diagrams/DocDiagram.vue'

export default {
    extends: DefaultTheme,
    Layout,
    enhanceApp(ctx: EnhanceAppContext) {
        setupCanaryTheme(ctx.app)
        ctx.app.component('PlaygroundEmbed', PlaygroundEmbed)
        ctx.app.component('DocDiagram', DocDiagram)
        DefaultTheme?.enhanceApp?.(ctx)
    }
}