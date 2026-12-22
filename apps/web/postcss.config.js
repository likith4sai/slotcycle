import tailwind from 'tailwindcss'

export default {
  plugins: [tailwind({ content: ['./apps/web/index.html', './apps/web/src/**/*.{ts,tsx}'] })],
}
