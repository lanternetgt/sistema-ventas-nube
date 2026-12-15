/** @type {import('tailwindcss').Config} */
export default {
  content: ['./index.html', './src/**/*.{js,jsx}'],
  theme: {
    extend: {
      colors: {
        // Color del negocio (se configura en Configuración → Negocio)
        primario: 'rgb(var(--primario) / <alpha-value>)',
      },
    },
  },
  plugins: [],
}
