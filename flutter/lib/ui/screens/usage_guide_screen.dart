import 'package:flutter/material.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../demo/demo_home.dart';

List<({IconData icon, String title, List<String> steps})>
get _topics => <({IconData icon, String title, List<String> steps})>[
  (
    icon: Icons.key_rounded,
    title: uiText("Пароль для входа"),
    steps: [
      uiText(
        "В настройках откройте «Безопасность» и выберите «Пароль для входа».",
      ),
      uiText(
        "Нажмите «Установить пароль» и введите новый пароль дважды. Если видите «Открыть MAX», нажмите эту кнопку и выберите тот же раздел в MAX на телефоне.",
      ),
      uiText(
        "Чтобы сменить пароль, нажмите «Изменить пароль». Введите текущий пароль, затем дважды новый и подтвердите изменение.",
      ),
      uiText(
        "Используйте хотя бы 6 символов. Нужны заглавная и строчная латинские буквы, цифра и спецсимвол.",
      ),
      uiText(
        "Если видите «Статус неизвестен», нажмите «Проверить ещё раз». Выберите «У меня есть пароль», только если помните текущий пароль.",
      ),
      uiText(
        "Чтобы защитить все профили на этом устройстве, откройте «Настройки» → «Блокировка MAXIM». Включите подтверждение входа и выберите, через сколько времени после сворачивания блокировать приложение.",
      ),
    ],
  ),
  (
    icon: Icons.switch_account_outlined,
    title: uiText("Профили"),
    steps: [
      uiText(
        "Выберите страну и введите номер без кода страны. Можно вставить и полный номер с «+».",
      ),
      uiText(
        "Откройте «Настройки» → «Добавить профиль» и войдите со вторым номером.",
      ),
      uiText(
        "Чтобы переключиться, удерживайте вкладку «Настройки» и нажмите на имя. На экране входа нажмите «Выбрать профиль».",
      ),
      uiText("Уведомления приходят только для активного профиля."),
    ],
  ),
  (
    icon: Icons.alternate_email_rounded,
    title: uiText("Почта для восстановления"),
    steps: [
      uiText("После установки пароля нажмите «Привязать почту»."),
      uiText(
        "Чтобы добавить или сменить адрес позже, в настройках безопасности откройте «Пароль для входа». Выберите «Привязать или изменить почту».",
      ),
      uiText("Введите пароль для входа и адрес почты. Нажмите «Получить код»."),
      uiText(
        "Введите код из письма и нажмите «Подтвердить почту». Никому не сообщайте код. Если MAXIM не подтвердил привязку, проверьте адрес в MAX.",
      ),
    ],
  ),
  (
    icon: Icons.qr_code_scanner_rounded,
    title: uiText("Вход по QR-коду"),
    steps: [
      uiText("На новом устройстве нажмите «Войти по QR-коду»."),
      uiText(
        "Откройте MAX на телефоне. Подойдёт и MAXIM, если в нём сохранился мобильный сеанс. Выберите «Настройки» → «Устройства» → «Сканировать QR-код».",
      ),
      uiText(
        "Сканируйте только код с экрана своего устройства. Если подтвердить чужой код, посторонний получит доступ к вашим чатам.",
      ),
      uiText(
        "Если оба экрана показывают код сверки, сравните буквы и цифры. Коды отличаются? Нажмите «Отмена» и прервите вход.",
      ),
      uiText(
        "Если всё верно, нажмите «Разрешить вход». Если на новом устройстве появится поле «Пароль 2FA», введите пароль для входа в MAX.",
      ),
    ],
  ),
  (
    icon: Icons.lock_outline_rounded,
    title: uiText("Шифрование чата и файлов"),
    steps: [
      uiText(
        "В чате нажмите Dark Message под именем собеседника. Дважды введите общий пароль чата и нажмите «Включить». Для каждого чата выберите свой пароль.",
      ),
      uiText(
        "Если выбрать «Запомнить на этом устройстве», чат сможет прочитать любой, кто откроет разблокированное приложение.",
      ),
      uiText(
        "Надпись «Шифрование включено» или «С шифрованием» означает, что MAXIM шифрует текст и файлы. Голосовые сообщения собеседник получит в файлах .darkm.",
      ),
      uiText(
        "В «Настройках» → Dark Message включите подтверждение для всех чатов или выберите отдельный чат. При повторном включении шифрования устройство попросит подтвердить действие. Если пароль чата не сохранён, его всё равно нужно ввести.",
      ),
      uiText(
        "Чтобы посмотреть одно сообщение или файл, нажмите на него. Если пароль сохранён, подтвердите действие на устройстве. Если отмените проверку, введите пароль чата. Шифрование отправки останется выключенным.",
      ),
      uiText(
        "Кнопка «Заблокировать» удаляет сохранённый пароль чата с телефона. Для чтения переписки он понадобится снова.",
      ),
    ],
  ),
  (
    icon: Icons.qr_code_rounded,
    title: uiText("Обмен паролем чата по QR"),
    steps: [
      uiText(
        "В чате откройте Dark Message и нажмите «Показать QR-код». Если пароля ещё нет, нажмите «Создать пароль для QR», затем «Включить».",
      ),
      uiText(
        "При встрече покажите код собеседнику. После сканирования покажите собеседнику шестизначный PIN.",
      ),
      uiText(
        "Чтобы отправить картинку, нажмите «Поделиться QR-кодом». Нажмите «Показать PIN» и запомните его до выбора получателя. Сообщите PIN по другому каналу связи.",
      ),
      uiText(
        "Чтобы получить пароль, откройте Dark Message в нужном чате. Выберите «Сканировать QR-код» или «Открыть QR из галереи».",
      ),
      uiText(
        "Введите PIN и нажмите «Применить». Проверьте название чата и нажмите «Включить» или «Разблокировать».",
      ),
    ],
  ),
  (
    icon: Icons.shield_outlined,
    title: uiText("Кто может звонить и приглашать в чат"),
    steps: [
      uiText(
        "В настройках откройте «Безопасность». В пунктах «Позвонить», «Пригласить в чат» и «Найти меня по номеру» выберите «Все» или «Контакты».",
      ),
      uiText(
        "Чтобы изменить сразу несколько настроек, откройте «Безопасный режим». Проверьте список и нажмите «Ограничить доступ». Изменения действуют на всех ваших устройствах.",
      ),
      uiText(
        "Сам безопасный режим и семейную защиту можно включить и выключить в приложении MAX.",
      ),
    ],
  ),
  (
    icon: Icons.mic_none_rounded,
    title: uiText("Голосовые сообщения"),
    steps: [
      uiText(
        "Когда поле сообщения пустое, удерживайте микрофон и говорите хотя бы секунду. Отпустите палец, чтобы отправить запись. Для отмены сдвиньте палец влево.",
      ),
      uiText(
        "Чтобы записать без удержания, коснитесь микрофона один раз. Записывайте хотя бы секунду. Когда закончите, нажмите стрелку для отправки или корзину для удаления. При включённом шифровании вместо стрелки появится замок.",
      ),
      uiText(
        "Чтобы послушать обычное голосовое сообщение, нажмите на него в чате. Нажмите ещё раз для паузы.",
      ),
    ],
  ),
  (
    icon: Icons.attach_file_rounded,
    title: uiText("Фото и файлы"),
    steps: [
      uiText(
        "Нажмите скрепку рядом с полем сообщения. Для фото и видео выберите «Галерея». Для документов нажмите «Файл», затем «Открыть файловый менеджер».",
      ),
      uiText("Выберите вложения, проверьте список и нажмите кнопку отправки."),
      uiText(
        "В Dark Message лимит на каждый исходный файл составляет 64 МиБ. Чтобы открыть его, собеседнику понадобится пароль чата.",
      ),
    ],
  ),
  (
    icon: Icons.schedule_rounded,
    title: uiText("Если сообщение не уходит"),
    steps: [
      uiText(
        "Если видите «В очереди на отправку», дождитесь подключения. MAXIM повторит отправку сам. Не отправляйте вторую копию.",
      ),
      uiText(
        "Если MAX отклонил сообщение, автоматические попытки прекращаются. Нажмите «повторить», если эта кнопка появилась. Если файл изменился или вы его переместили, выберите его заново.",
      ),
      uiText(
        "Появился вопрос «Отправить без шифрования?» Если нужна защита, нажмите «Отмена», включите Dark Message и создайте сообщение заново.",
      ),
    ],
  ),
  (
    icon: Icons.call_outlined,
    title: uiText("Аудио- и видеозвонки"),
    steps: [
      uiText(
        "На телефоне можно позвонить одному собеседнику. Входящие звонки пока недоступны. Звонки проходят без защиты Dark Message.",
      ),
      uiText(
        "В личном чате нажмите трубку или камеру. Проверьте имя собеседника и нажмите «Позвонить».",
      ),
      uiText(
        "Если звонок не начинается, во вкладке «Звонки» нажмите три точки. Выберите «Диагностика звонков» и нажмите «Проверить доступ». Вызова при этом не будет.",
      ),
    ],
  ),
];

class UsageGuideScreen extends StatelessWidget {
  const UsageGuideScreen({super.key, this.openPassword = false});

  final bool openPassword;

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final topics = _topics;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(uiText("Как пользоваться MAXIM"))),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                children: [
                  if (!openPassword)
                    Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      color: colors.primaryContainer,
                      elevation: 0,
                      clipBehavior: Clip.antiAlias,
                      child: ListTile(
                        key: const Key('openPracticeProfile'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        textColor: colors.onPrimaryContainer,
                        iconColor: colors.onPrimaryContainer,
                        title: Text(
                          uiText('Открыть учебный профиль'),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            uiText(
                              'Попробуйте чаты и Dark Message без входа в MAX. Данные учебного профиля удаляются при выходе из него.',
                            ),
                          ),
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap:
                            () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => const DemoHome(),
                              ),
                            ),
                      ),
                    ),
                  for (final topic in topics)
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      color: colors.surfaceContainerLow,
                      elevation: 0,
                      clipBehavior: Clip.antiAlias,
                      child: ExpansionTile(
                        initiallyExpanded:
                            openPassword && topic == topics.first,
                        shape: const Border(),
                        collapsedShape: const Border(),
                        leading: Icon(topic.icon),
                        title: Text(topic.title),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          8,
                        ),
                        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final step in topic.steps)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Text(
                                step,
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  color: colors.onSurface,
                                  height: 1.4,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
