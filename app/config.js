// Conexión con la base de datos (Supabase).
// Completá las dos líneas con los datos de Supabase → Project Settings → API:
//   supabaseUrl: "Project URL"
//   supabaseKey: la clave "anon public" (o "publishable"). Es pública: está pensada para ir en la app.
// NUNCA pongas acá la clave "service_role" ni "secret".
window.SIMVIOSIS_CONFIG = {
  supabaseUrl: 'https://rzkxnjzuyiuunkgodhln.supabase.co',
  supabaseKey: 'sb_publishable_do4VO3DSpHk2KCPA9_g1eg_8Dnz0-El',
  texto: false, // poner true cuando la función 'transcribir' y sus claves de Cloudflare estén listas en Supabase
  google: false, // poner true cuando Google esté activado en Supabase
  apple: false   // activar cuando haya cuenta de Apple Developer
};
