# Plumero

App nativa de macOS, gratuita y de código abierto, hermana de Escoba. Escoba libera disco; Plumero libera memoria y procesador.

**Supuestos (inferidos del pedido y de una medición real del 16-dic-2026, sin entrevista):**

- Usuario: quien trabaja con muchas apps, sesiones de agentes y herramientas de desarrollo abiertas, y nota la Mac lenta sin saber por qué.
- Trabajo a resolver: entender en un minuto por qué está lenta (memoria, swap, carga) y cerrar lo que sobra sin romper nada.
- Modo: Operate. Controles nativos, tipografía del sistema, color contenido. Mismo lenguaje visual que Escoba (color paja como único acento).
- Diferencial: la vista «Sobras de trabajo», que encuentra tests colgados, procesos huérfanos y servidores auxiliares de sesiones de agentes, que ningún monitor agrupa.
- Principios: mirar no cambia nada; nada se cierra sin tildarlo y confirmarlo; primero se pide cerrar con buenos modales y solo se fuerza si se pide; nunca toca procesos del sistema ni de otro usuario.
- Trabajo conjunto con Escoba: cuando el disco está casi lleno, Plumero lo dice y abre Escoba; el swap necesita disco libre.
- Anti-objetivos: alarmismo, «optimizadores» mágicos de memoria, procesos residentes, telemetría. El vigía respeta esto: launchd lo despierta cada 10 minutos, mide una vez, avisa si hace falta y termina; nunca cierra nada por su cuenta.
