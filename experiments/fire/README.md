# Эксперимент: огонь вместо линий во вступлении

Не включён в приложение: по сравнению с линиями выглядел «игровым», менее премиально. Сохранён как отправная точка.

- `fire-version.patch` — изменения относительно коммита `6246252` (линии): новый `Fire.swift` (шейдер Metal, собирается из исходника при запуске — полного Xcode с компилятором metal нет), огонь и искры вместо линий и колец в `Intro.swift`, `Fire.swift` в `build.sh`.
- `frames.png` — кадры через каждые 0,8 с.

Применить и посмотреть:

```sh
git apply experiments/fire/fire-version.patch
./build.sh && "build/Heat Pulse.app/Contents/MacOS/Heat" --intro
```

Откатить: `git checkout -- Intro.swift build.sh && rm Fire.swift`.

В приложение вместо этого варианта вошёл «огонь как свет» (из ChatGPT): линии остаются, под ними полупрозрачный жар вдоль лент — `Fire.swift`, `FireShader.swift`.
