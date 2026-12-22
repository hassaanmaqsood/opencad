import { defineConfig } from 'vitepress';

const guideSidebar = [
  {
    text: 'Getting Started',
    items: [
      { text: 'Overview & Studio Guide', link: '/guide/' },
      { text: 'Interactive Showcase', link: '/guide/showcase' },
      { text: 'Getting Started by Platform', link: '/guide/getting-started' },
      { text: 'Embedded C/C++ (Edge SDK — Experimental)', link: '/guide/edge-sdk' },
      { text: 'ESP32-C3 OLED Handheld CAD Example', link: '/guide/esp32c3-oled-cad' },
      { text: 'System Architecture', link: '/guide/architecture' },
    ],
  },
  {
    text: 'Examples & Techniques',
    items: [
      { text: 'CDML Tricks & Live Recipes', link: '/guide/recipes' },
      { text: '22-Model Examples Catalog', link: '/guide/examples' },
      { text: 'SDK & Multi-Body Workflows', link: '/guide/complex-examples' },
    ],
  },
  {
    text: 'Deep-Dives',
    items: [
      { text: 'Mathematical Foundations', link: '/guide/math-foundations' },
      { text: 'Peer-Kernel Benchmarks', link: '/guide/benchmarks' },
    ],
  },
  {
    text: 'Design System',
    items: [
      { text: 'OpenCAD Design System', link: '/guide/design-system' },
    ],
  },
];

export default defineConfig({
  title: 'OpenCAD',
  description: 'Merging B-Rep, CSG & Implicit Fields in One Math Core — CDML v1.0 & Zig/WASM CAD Kernel',
  base: '/opencad/',
  cleanUrls: true,
  ignoreDeadLinks: true,
  markdown: {
    math: true,
  },
  head: [
    ['script', {}, `if (typeof window !== 'undefined' && (location.pathname === '/opencad/' || location.pathname === '/opencad/index.html' || location.pathname === '/') && /(?:^|[?&])(?:embed|cdml|src|gui|vars|probes|exports|figure)=/.test(location.search)) { location.replace('/opencad/studio/' + location.search); }`],
    ['link', { rel: 'icon', type: 'image/svg+xml', href: '/opencad/brand/opencad-logo-fill.svg' }],
    ['link', { rel: 'preconnect', href: 'https://fonts.googleapis.com' }],
    ['link', { rel: 'preconnect', href: 'https://fonts.gstatic.com', crossorigin: '' }],
    ['link', { href: 'https://fonts.googleapis.com/css2?family=IBM+Plex+Mono:ital,wght@0,300;0,400;0,500;0,600;0,700;1,400&display=swap', rel: 'stylesheet' }],
  ],
  themeConfig: {
    logo: '/brand/opencad-logo-fill.svg',
    siteTitle: 'OpenCAD',
    nav: [
      { text: 'Guide', link: '/guide/' },
      { text: 'Reference', link: '/reference/cdml-spec' },
      { text: 'Announcements', link: '/announcements/' },
      { text: 'Sponsor', link: '/sponsor' },
      { text: 'Work With Me', link: '/work-with-me' },
      { text: 'Studio ↗', link: '/studio/', target: '_self' },
    ],
    sidebar: {
      '/guide/': guideSidebar,
      '/reference/': [
        {
          text: 'Specifications & API',
          items: [
            { text: 'CDML v1.0 Specification', link: '/reference/cdml-spec' },
            { text: 'Polyglot API Reference', link: '/reference/polyglot-api' },
            { text: 'Bidirectional Solver Field ABI', link: '/reference/solver-field-abi' },
            { text: 'LLM & Agent Authoring Skill', link: '/reference/skill' },
          ],
        },
      ],
      '/announcements/': [
        {
          text: 'Announcements',
          items: [
            { text: 'Latest Releases & News', link: '/announcements/' },
            { text: 'ESP32-C3 & 128×64 OLED Handheld CAD', link: '/announcements/esp32c3-handheld-cad' },
            { text: 'Experimental: OpenCAD Edge SDK', link: '/announcements/opencad-edge-experimental' },
            { text: 'FEAScript × OpenCAD Thermal Loop', link: '/announcements/feascript-thermal-loop' },
            { text: 'Changelog', link: '/announcements/changelog' },
          ],
        },
      ],
    },
    socialLinks: [
      { icon: 'github', link: 'https://github.com/hassaanmaqsood/opencad' },
    ],
    search: {
      provider: 'local',
    },
    footer: {
      message: 'Released under the Apache-2.0 License.',
      copyright: 'OpenCAD — One Mathematical Core (B-Rep · CSG · Implicit)',
    },
  },
});
