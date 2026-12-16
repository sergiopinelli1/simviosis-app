// Arma app/index.html: mete el motor (demo/engine.js) dentro de app.src.html.
// Uso: node app/build.js
const fs = require('fs'), path = require('path');
const src = fs.readFileSync(path.join(__dirname, 'app.src.html'), 'utf8');
const engine = fs.readFileSync(path.join(__dirname, '..', 'demo', 'engine.js'), 'utf8');
fs.writeFileSync(path.join(__dirname, 'index.html'), src.replace('/*ENGINE*/', () => engine));
console.log('app/index.html listo');
