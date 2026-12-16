# Simviosis · app de turnos

**App real (conectada a Supabase):** carpeta `app/`, publicada en https://sergiopinelli1.github.io/simviosis-app/app/. Cómo ponerla en marcha: [docs/CONECTAR-SUPABASE.md](docs/CONECTAR-SUPABASE.md).

## Demo

Demo navegable (cliente + panel de host) con el motor de disponibilidad real.

- `index.html`: la demo lista para abrir (se sirve con GitHub Pages).
- `demo/engine.js`: motor de disponibilidad (cupos por equipo, circuitos encadenados, contraste, bloqueos, límite semanal). JS puro, reutilizable en la app Expo/React Native.
- `demo/app.src.html`: interfaz. Para regenerar `index.html`, reemplazar `/*ENGINE*/` por el contenido de `engine.js`.
- `demo/test.js`: pruebas rápidas del motor (`node demo/test.js` desde `demo/`).
