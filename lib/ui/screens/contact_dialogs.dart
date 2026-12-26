import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:maxim_messenger/l10n/strings.dart';

import '../../data/max/models/contact.dart';

enum ContactAction { create, find, search, device, importBook }

Future<ContactAction?> chooseContactAction(
  BuildContext context, {
  required bool phonebook,
}) {
  Widget choices(BuildContext sheet) {
    Widget item(IconData icon, String text, ContactAction value) => ListTile(
      leading: Icon(icon, color: Theme.of(sheet).colorScheme.primary),
      title: Text(text),
      onTap: () => Navigator.of(sheet).pop(value),
    );
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 12),
      children: [
        item(
          Icons.person_search_outlined,
          uiText("Найти человека в MAX"),
          ContactAction.search,
        ),
        item(
          Icons.dialpad_outlined,
          uiText("Добавить по номеру"),
          ContactAction.find,
        ),
        item(
          Icons.person_add_alt,
          uiText("Создать контакт в MAX"),
          ContactAction.create,
        ),
        if (phonebook) ...[
          const Divider(),
          item(
            Icons.add_box_outlined,
            uiText("Создать контакт в телефоне"),
            ContactAction.device,
          ),
          item(
            Icons.contacts_outlined,
            uiText("Импорт из адресной книги"),
            ContactAction.importBook,
          ),
        ],
      ],
    );
  }

  if (phonebook) {
    return showModalBottomSheet<ContactAction>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheet) => SafeArea(child: choices(sheet)),
    );
  }
  return showDialog<ContactAction>(
    context: context,
    builder:
        (ctx) => SimpleDialog(
          title: Text(uiText("Добавить контакт")),
          children: [SizedBox(width: 380, child: choices(ctx))],
        ),
  );
}

/// Editing and saving take place in the system's own UI. The name never
/// becomes a directory query, even when the editor returns a phone number.
Future<void> createPhoneContact(BuildContext context) async {
  try {
    await FlutterContacts.openExternalInsert();
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(uiText("Проверьте запись в контактах телефона.")),
        ),
      );
    }
  }
}

typedef ContactDetails = ({String firstName, String lastName, String phone});

Future<ContactDetails?> confirmContact(
  BuildContext context, {
  required MaxContact? person,
  required String initialPhone,
}) {
  var first = '';
  var last = '';
  var phone = initialPhone;
  return showDialog<ContactDetails>(
    context: context,
    builder:
        (ctx) => StatefulBuilder(
          builder: (ctx, update) {
            final number = contactPhone(phone);
            final valid =
                person != null || (number != null && first.trim().isNotEmpty);
            return AlertDialog(
              scrollable: true,
              title: Text(uiText("Добавить в MAX")),
              content: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (person != null) ...[
                      Text(
                        person.name ??
                            person.phone ??
                            uiText("Контакт {0}", [person.id]),
                        style: Theme.of(ctx).textTheme.titleMedium,
                      ),
                      if (person.name != null && person.phone != null)
                        Text(person.phone!),
                      const SizedBox(height: 10),
                      Text(uiText("Сохранить этого человека в контактах MAX?")),
                    ] else ...[
                      TextFormField(
                        autofocus: true,
                        maxLength: 60,
                        textCapitalization: TextCapitalization.words,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: uiText("Имя"),
                          counterText: '',
                        ),
                        onChanged: (value) => update(() => first = value),
                      ),
                      const SizedBox(height: 10),
                      TextFormField(
                        maxLength: 60,
                        textCapitalization: TextCapitalization.words,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(
                          labelText: uiText("Фамилия"),
                          counterText: '',
                        ),
                        onChanged: (value) => update(() => last = value),
                      ),
                      const SizedBox(height: 10),
                      TextFormField(
                        keyboardType: TextInputType.phone,
                        initialValue: initialPhone,
                        decoration: InputDecoration(
                          labelText: uiText("Телефон"),
                          hintText: '+7 (___) ___-__-__',
                          helperMaxLines: 3,
                          helperText:
                              number ??
                              uiText(
                                "Введите полный номер телефона с кодом страны.",
                              ),
                        ),
                        onChanged: (value) => update(() => phone = value),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        uiText(
                          "При сохранении имя и номер будут переданы в MAX.",
                        ),
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: Text(uiText("Отмена")),
                ),
                FilledButton(
                  onPressed:
                      valid
                          ? () => Navigator.of(ctx).pop((
                            firstName: first.trim(),
                            lastName: last.trim(),
                            phone: number ?? '',
                          ))
                          : null,
                  child: Text(uiText("Сохранить в MAX")),
                ),
              ],
            );
          },
        ),
  );
}
