import type { Theme } from 'vitepress';
import DefaultTheme from 'vitepress/theme';
import './custom.css';

export default {
  extends: DefaultTheme,
  enhanceApp({ app, siteData }) {
    // VitePress only exposes $frontmatter and $params to Markdown; add $theme so pages can use
    // `{{ $theme.appitoolVersion }}` (see config.mts).
    Object.defineProperty(app.config.globalProperties, '$theme', {
      get: () => siteData.value.themeConfig,
    });
  },
} satisfies Theme;
