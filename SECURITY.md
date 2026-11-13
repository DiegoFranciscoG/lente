# Política de seguridad

## Reportar una vulnerabilidad

No abras un issue público. Escríbeme por GitHub (perfil DiegoFranciscoG) con los pasos para reproducir el problema y, si puedes, el archivo o el mapa que lo provoca. Respondo en un máximo de 7 días.

Interesan en especial:

- Un archivo que haga caer a LENTE o lo haga leer fuera de los límites del archivo.
- Un mapa `.lua` que consiga salir de la caja de arena, abrir archivos, ejecutar procesos o no terminar nunca.
- Cualquier camino por el que LENTE modifique el archivo que analiza.

## Qué es LENTE y qué no

LENTE es una herramienta **defensiva de análisis estático**. No ejecuta lo que analiza, no depura procesos, no toca la red, no genera exploits ni modifica binarios, y no elude cifrado ni medidas de protección: si el objetivo está cifrado o protegido, se detiene. Un reporte que pida lo contrario no es una vulnerabilidad.

## Prácticas aplicadas en este proyecto

- **Solo lectura por construcción**: el archivo se abre en modo lectura y se mapea sin permiso de escritura.
- **Caja de arena de Lua**: entorno por lista blanca, carga solo en modo texto, límite de instrucciones y de memoria.
- **Entradas no confiables**: toda lectura comprueba límites; los binarios se publican con las comprobaciones de seguridad activas (`ReleaseSafe`); el motor se somete a fuzzing.
- **Dependencias fijadas**: versión y hash de cada dependencia en `toolchain.env` y `build.zig.zon`.
- **Sin secretos**: el proyecto no usa credenciales. Aun así, gitleaks escanea cada push y cada pull request.
- **SQL parametrizado**: las consultas a SQLite usan sentencias preparadas con parámetros.
