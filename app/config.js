// Conexión con la base de datos (Supabase).
// Completá las dos líneas con los datos de Supabase → Project Settings → API:
//   supabaseUrl: "Project URL"
//   supabaseKey: la clave "anon public" (o "publishable"). Es pública: está pensada para ir en la app.
// NUNCA pongas acá la clave "service_role" ni "secret".
window.SIMVIOSIS_CONFIG = {
  supabaseUrl: 'https://rzkxnjzuyiuunkgodhln.supabase.co',
  supabaseKey: 'sb_publishable_do4VO3DSpHk2KCPA9_g1eg_8Dnz0-El',
  texto: true, // paso a texto de los audios del diario (función 'transcribir'); false lo apaga
  google: false, // poner true cuando Google esté activado en Supabase
  apple: false   // activar cuando haya cuenta de Apple Developer
};
