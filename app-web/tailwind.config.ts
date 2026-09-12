import type { Config } from "tailwindcss";

const config: Config = {
  content: ["./app/**/*.{ts,tsx}", "./components/**/*.{ts,tsx}"],
  theme: {
    extend: {
      colors: {
        ink: {
          DEFAULT: "#101E2B",
          light: "#1B2E40",
          muted: "#4C5F6E",
        },
        paper: {
          DEFAULT: "#EEF1F0",
          surface: "#FBFBF9",
        },
        canal: {
          DEFAULT: "#1F6F6B",
          light: "#2C8F89",
          dim: "#DDEBE9",
        },
        brass: {
          DEFAULT: "#B8863B",
          light: "#D3A55E",
          dim: "#F3E7D2",
        },
        brick: {
          DEFAULT: "#A34C3D",
          dim: "#F5E1DD",
        },
        line: "#D7DBD9",
      },
      fontFamily: {
        display: ["var(--font-fraunces)", "ui-serif", "Georgia", "serif"],
        sans: ["var(--font-plex)", "ui-sans-serif", "system-ui", "sans-serif"],
      },
    },
  },
  plugins: [],
};

export default config;
