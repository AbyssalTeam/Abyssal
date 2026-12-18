# Guía: GitHub → Arch Linux → compilar → probar

## 1. GitHub

**Una sola vez**
```bash
sudo pacman -S --needed git github-cli
git config --global user.name  "Tu Nombre"
git config --global user.email "tu@correo"
gh auth login            # GitHub.com → SSH → generar clave → navegador
gh auth status
```

**Traer el repo y aplicar la actualización**
```bash
git clone git@github.com:AbyssalTeam/Abyssal.git && cd Abyssal
git switch -c engine                       # trabaja en una rama
git am ~/Descargas/abyssal-engine.patch    # (si algo falla: git am --abort)
git push -u origin engine
gh pr create --fill && gh pr merge --merge # o ábrelo en la web; main dispara la CI
```

**La CI** (`.github/workflows/build.yml`) en cada push a `main`: instala Flutter (versión de `.flutter-version`), `tool/bootstrap_android.sh`, `flutter test test/engine`, `flutter build apk --release` y sube `abyssal-apk`.
```bash
gh run watch                              # seguir la ejecución
gh run download -n abyssal-apk            # bajar el APK
adb install -r app-release.apk
```

## 2. Arch Linux

```bash
bash tool/setup_arch.sh        # JDK 17, adb, Flutter 3.27.1, Android SDK 34/35, entorno
# cierra sesión si te añadió al grupo adbusers; abre terminal nueva
flutter doctor -v              # debe estar OK en Flutter y Android toolchain
```
Lo que instala (por si prefieres hacerlo a mano): `pacman -S git curl unzip zip xz which make jdk17-openjdk android-tools android-udev clang cmake ninja pkgconf`; Flutter por `git clone -b 3.27.1 https://github.com/flutter/flutter ~/development/flutter`; SDK con `sdkmanager "platform-tools" "platforms;android-35" "build-tools;35.0.0"`; variables en `~/.config/abyssal-env.sh` (`JAVA_HOME`, `ANDROID_HOME`, `PATH`). Si usas **fish**: `fish_add_path ~/development/flutter/bin ~/Android/Sdk/platform-tools; set -Ux JAVA_HOME /usr/lib/jvm/java-17-openjdk; set -Ux ANDROID_HOME ~/Android/Sdk`.

`flutter doctor` puede quejarse de Chrome o del toolchain de Linux: **es irrelevante** (solo se compila para Android).

**Móvil:** Ajustes → Acerca del teléfono → pulsa 7 veces *Número de compilación* → Opciones de desarrollador → **Depuración USB**. Conecta, acepta la huella RSA y comprueba `adb devices -l` (debe decir `device`, no `unauthorized`).
Sin cable: Depuración inalámbrica → *Vincular con código* → `adb pair IP:PUERTO` → `adb connect IP:PUERTO`.

## 3. Compilar

```bash
make bootstrap     # genera android/ y aplica parches (Gradle 8.9, AGP 8.7.3, SDK 35). Idempotente.
make get           # flutter pub get
make run           # compila, instala y abre con hot reload (r recarga · R reinicia · q sale)
make apk           # APK debug  → build/app/outputs/flutter-apk/app-debug.apk
make release       # APK release → .../app-release.apk
make install       # instala el release en el móvil conectado
git add android && git commit -m "android/ generado" && git push   # una vez
```
El primer build tarda varios minutos (descarga Gradle y dependencias); los siguientes, segundos.

## 4. Probar (de más rápido a más completo)

| Nivel | Comando | Qué valida |
|---|---|---|
| Motor | `make test` | 99 tests, sin móvil (≈ segundos) |
| Motor + red real | `make demo URL=https://ejemplo.com/feed` (`ARGS="--resolve -v"`) | Detección, formatos, planes de reproducción y diagnóstico contra sitios de verdad |
| Análisis | `make analyze` | Errores de tipos/imports |
| En el móvil | `make run` | UI, WebView, vídeo, offline |

**Escenarios manuales:**
1. *Detección:* pega un canal de YouTube, un blog, `r/…`, un perfil de Bluesky y una web de cómics; mira la pestaña **Log** (categorías `DETECT`, `RSS`, `JSON`, `RESOLVE`…).
2. *Online → Offline:* con el feed abierto activa el modo avión → debe aparecer **Buceando...** al final y seguir el scroll sin saltos; al reactivar la red, el marcador de superficie.
3. *Wi-Fi vs datos:* con datos móviles no debe crecer la caché (`CACHE`/`VAULT` en el Log).
4. *Bóveda:* guarda un capítulo → modo avión → debe verse completo. Exporta e importa el `.json` en otra instalación.

**Logs:** `make logcat` (en vivo) · `make log` (trae `abyssal.log`, solo builds debug).

## 5. Problemas típicos

| Síntoma | Causa / arreglo |
|---|---|
| `adb devices` → `unauthorized` | Revoca autorizaciones USB en el móvil y vuelve a conectar; `adb kill-server && adb start-server` |
| `adb devices` vacío | Cable de solo carga, falta `android-udev`, o no estás en `adbusers` (cierra sesión tras el script) |
| `Unsupported class file major version` | Java distinto de 17: `export JAVA_HOME=/usr/lib/jvm/java-17-openjdk` |
| `Android SDK not found` / licencias | `flutter config --android-sdk ~/Android/Sdk`; `yes \| flutter doctor --android-licenses` |
| `requires Android Gradle plugin 8.x` | Ejecuta `make bootstrap` (fija AGP 8.7.3 + Gradle 8.9) |
| Gradle se queda sin memoria | `echo "org.gradle.jvmargs=-Xmx3g" >> android/gradle.properties` |
| El build falla solo en CI | Mira el paso *Preparar Android*: imprime las versiones aplicadas |
| YouTube "Error 153" | Se carga con `baseUrl` propio; si persiste, el vídeo no permite embeds → "Abrir página" |
| Reddit 403 | Esperado sin OAuth desde 05/2026; usa Bluesky/Lemmy/Mastodon o un portal con sesión |
