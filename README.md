# Plumero

App gratuita y de código abierto para entender por qué una Mac está lenta y cerrar lo que sobra. Es la hermana de [Escoba](../escoba): Escoba libera disco, Plumero libera memoria y procesador.

![Ícono de Plumero](Recursos/icono.png)

## Qué hace

- **Resumen.** Dice en una frase si la memoria alcanza, cuánto se comprimió y cuánto se mudó al disco, y enumera las causas.
- **Qué ocupa la memoria.** Cada app sumada con todo lo que abrió: pestañas, conectores, tareas. Tildar una le pide salir.
- **Sobras de trabajo.** Tests que siguen corriendo mucho después de lanzados, procesos de desarrollo que quedaron sin dueño y sesiones de agentes (Claude Code, Codex) con sus conectores.
- **Arranca solo.** Actualizadores y servicios de terceros que macOS inicia sin que los abras, explicados en castellano llano. Cada uno se puede quitar del arranque: se detiene y deja de iniciarse solo, sin desinstalar nada, y se devuelve desde la misma pantalla. Para los servicios del sistema, macOS pide la contraseña. Desde «Más» también se puede eliminar de la computadora: Plumero arma la lista de lo que el programa dejó instalado (a partir del recibo de su instalador), la muestra y, si la confirmás, lo manda todo a la Papelera.

## Cómo cuida lo abierto

- Mirar no cambia nada. Nada se cierra sin tildarlo y confirmarlo en una lista final.
- Primero pide cerrar. Lo que no responde queda abierto, y forzarlo es un segundo paso explícito.
- Nunca toca procesos del sistema, de otro usuario, ni a sí misma o al programa que la abrió.
- Eliminar un programa no borra nada: lo mueve a la Papelera con su ubicación original, y nunca toca carpetas del sistema ni carpetas compartidas con otros programas.
- Comprueba que cada proceso sea el mismo que se midió (número y hora de arranque) antes de cerrarlo.
- No se conecta a internet, no recopila datos y no deja procesos corriendo: mide con la ventana abierta, y el vigía (opcional) mide una vez y termina.

## El vigía

Un aviso a tiempo, sin dejar nada residente. Cada 10 minutos el sistema despierta a Plumero, que mide en menos de un segundo, y termina. Manda una notificación cuando:

- hay más de 4 GB de memoria pasados al disco (swap), o
- hay tests corriendo hace más de 30 minutos.

El mismo aviso no se repite antes de una hora. Solo avisa: cerrar algo sigue siendo decisión tuya, desde la ventana.

```bash
Plumero.app/Contents/MacOS/Plumero --instalar-vigia
```

```bash
Plumero.app/Contents/MacOS/Plumero --quitar-vigia
```

Deja un renglón por medición en `~/Library/Logs/Plumero-vigia.log`. Si movés la app de carpeta, volvé a instalarlo.

## Junto con Escoba

Cuando el disco está casi lleno, el Resumen lo avisa y abre Escoba: la memoria que no entra se muda al disco y necesita lugar libre.

## Compilar

Alcanza con las herramientas de línea de comandos de Xcode (`xcode-select --install`):

```bash
./empaquetar.sh
```

Deja `Plumero.app`, un `.zip` y un `.dmg` en `dist/`. Para probar el motor sin la interfaz:

```bash
dist/Plumero.app/Contents/MacOS/Plumero --diagnostico
```

```bash
dist/Plumero.app/Contents/MacOS/Plumero --probar-cierre
```

Requiere macOS 14 o posterior.

## Licencia

MIT.
