import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

// Served from https://wwdrew.github.io/Cantella/ on GitHub Pages.
export default defineConfig({
  site: 'https://wwdrew.github.io',
  base: '/Cantella',
  integrations: [
    starlight({
      title: 'Cantella',
      description: 'Self-hosted music library management.',
      social: [
        { icon: 'github', label: 'GitHub', href: 'https://github.com/wwdrew/Cantella' },
      ],
      sidebar: [
        {
          label: 'Get started',
          items: [
            { label: 'What Cantella is', slug: 'guides/what-is-cantella' },
            { label: 'Install', slug: 'guides/install' },
            { label: 'Configuration', slug: 'guides/configuration' },
            { label: 'Libraries', slug: 'guides/libraries' },
            { label: 'First steps', slug: 'using/first-steps' },
          ],
        },
        {
          label: 'Using Cantella',
          items: [
            { label: 'Overview and search', slug: 'using/overview-and-search' },
            { label: 'Artists', slug: 'using/artists' },
            { label: 'Albums and releases', slug: 'using/albums-and-releases' },
            { label: 'Discover', slug: 'using/discover' },
            { label: 'Wanted and Downloads', slug: 'using/acquisition' },
            { label: 'Metadata', slug: 'using/metadata' },
            { label: 'Files, history and recovery', slug: 'using/files-and-history' },
            { label: 'Activity and jobs', slug: 'using/activity-and-jobs' },
            { label: 'Your Discogs', slug: 'using/your-discogs' },
          ],
        },
        {
          label: 'Settings',
          items: [
            { label: 'Your settings', slug: 'settings/your-settings' },
            { label: 'Storage Roots', slug: 'settings/storage-roots' },
            { label: 'Integrations', slug: 'settings/integrations' },
            { label: 'Acquisition', slug: 'settings/acquisition' },
            { label: 'Download Rules', slug: 'settings/download-rules' },
            { label: 'Conversion', slug: 'settings/conversion' },
            { label: 'Rip verification', slug: 'settings/rip-verification' },
            { label: 'ReplayGain', slug: 'settings/replaygain' },
            { label: 'Metadata rules', slug: 'settings/metadata-rules' },
            { label: 'Users and roles', slug: 'settings/users' },
          ],
        },
        {
          label: 'Reference',
          items: [
            { label: 'Backups and updates', slug: 'guides/backups-and-updates' },
            { label: 'Glossary', slug: 'concepts/glossary' },
            { label: 'AI disclosure', slug: 'guides/ai-disclosure' },
          ],
        },
      ],
    }),
  ],
});
