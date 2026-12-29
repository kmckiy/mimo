# Компоненты

Исходники оболочки доступны в этом репозитории. Сторонние компоненты сохраняют свои лицензии. Уведомления также доступны в `mimo.app/Contents/Resources/Licenses`.

| Часть | Источник и условия |
|---|---|
| Whisper | [whisper.cpp 1.9.6](../Engines/Whisper/build.sh) и [Whisper от OpenAI](https://github.com/openai/whisper), лицензии MIT. [Модель Q5_0](https://huggingface.co/ggerganov/whisper.cpp/blob/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin) |
| TinyASR | [Исходники, пин и сборка](../Engines/TinyASR). Отдельная программа и веса TinyASR под GPL-3.0-or-later. Файлы Silero VAD под MIT. [Уведомления](../Engines/TinyASR/NOTICE.txt) |
| Parakeet | [Модель NVIDIA и Core ML-конверсия](../Engines/Parakeet/Licenses/Parakeet-NOTICE.txt) под CC BY 4.0, FluidAudio под Apache 2.0, [лицензия fastcluster](../Engines/Parakeet/Licenses/fastcluster-LICENSE.txt) |

Обычный образ диска содержит три подписанных движка и список файлов с размерами и контрольными суммами. Веса скачиваются только по запросу. Сборка с флагом `--full` дополнительно содержит все модели. В Git хранятся код, сценарии сборки, манифесты и контрольные суммы. Для каждой сборки используйте исходники того же тега, включая каталог `Engines/TinyASR/vendor`.
