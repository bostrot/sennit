import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  ChatMember member(
    String name, {
    String? id,
    bool admin = false,
    bool self = false,
    bool invited = false,
  }) => ChatMember(
    userId: id ?? '@${name.toLowerCase().replaceAll(' ', '_')}:hs',
    roomId: '!g:hs',
    network: ChatNetwork.whatsapp,
    displayName: name,
    isAdmin: admin,
    isSelf: self,
    invited: invited,
  );

  test('the user first, then admins, then everyone by name, invites last', () {
    final sorted = [
      member('zoe'),
      member('Invited Ian', invited: true),
      member('Bob', admin: true),
      member('anna'),
      member('Me', self: true),
    ]..sort(ChatMember.compare);
    expect(sorted.map((m) => m.displayName), [
      'Me',
      'Bob',
      'anna',
      'zoe',
      'Invited Ian',
    ]);
  });

  test('a row can stand for several members, found by any of their ids', () {
    const mara = ChatMember(
      userId: '@signal_1:hs',
      roomId: '!g:hs',
      network: ChatNetwork.signal,
      displayName: 'Mara',
      memberCount: 2,
      otherUserIds: ['@signal_2:hs'],
    );
    expect(ChatMember.countOf([mara, member('Me', self: true)]), 3);
    expect(mara.matches('signal_2'), isTrue);
  });

  test('a search matches the start of any word of the name, or the id', () {
    final anna = member('Anna Schmidt', id: '@whatsapp_4915112345678:hs');
    expect(anna.matches(''), isTrue);
    expect(anna.matches('ann'), isTrue);
    expect(anna.matches('SCHM'), isTrue);
    expect(anna.matches('nna'), isFalse);
    expect(anna.matches('49151'), isTrue);
  });
}
