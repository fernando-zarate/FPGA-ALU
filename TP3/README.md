# TUI para interactuar con la Debug Unit

## como usarla

desde TP3/host/ y con la placa ya programada

```sh
python3 -m venv .venv
source .venv/bin/activate
pip install -e .
python3 -m riscv_tui --port /dev/ttyUSB1 --allow-hardware-upload
```

## Ejecutar con `riscv.sh`

Desde la carpeta `TP3`, ejecuta:

```sh
./riscv.sh
```
El script comprueba que python3 esté disponible y crea `host/.venv` si todavía no existe. Luego activa ese entorno virtual, verifica si el paquete tp3-riscv-tui ya está instalado y, si no lo está, lo instala desde host/.
Luego inicia la TUI usando el puerto serie `/dev/ttyUSB1`.

> [!Note] 
> Si el paquete ya está instalado, el script saltea la instalación. 
> Si posteriormente cambias el código o las dependencias, hay que actualizarlo manualmente:

```sh
cd host
source .venv/bin/activate
python -m pip install -e .
```

## interactuar con la TUI 

primero es necesario conectar la placa, apretar el boton de Connect o F9.

En la seccion "program" podemos escribir el programa que vamos a ejecutar en el pipeline e inicializar los registros. 

Luego con Replace IMEM + Init o Crtl+U reprogramamos la instruccion memory sin re sintetizar el pipeline.

Despues de ejecutar 5 steps vemos que se ejecuto el WB y se actualizo el registro.
