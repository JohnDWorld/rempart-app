import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/app/theme.dart';
import 'package:rempart_app/presentation/widgets/chat/message_input.dart';

/// « Répondre » doit ouvrir le clavier (REMPART-37).
///
/// Jusqu'au 2026-12-12, la citation s'affichait au-dessus de la barre et le
/// champ restait sans focus : il fallait encore le viser pour écrire, alors
/// qu'on venait de dire qu'on répondait. Le focus est tenu par l'écran de
/// conversation, et non par la barre, parce que la barre ne sait pas d'où
/// vient la citation : celle qu'un brouillon remet à l'ouverture ne doit rien
/// ouvrir du tout.
///
/// Le parcours est rejoué tel qu'il se fait : la feuille d'options se retire
/// (`Navigator.pop`), puis l'écran demande le focus. L'ordre compte, c'est
/// pendant le retrait de la feuille que la demande part : le nœud devient
/// l'enfant focalisé de la portée de l'écran, et prend le focus quand la
/// feuille a fini de se retirer. Les deux feuilles sont essayées, celle
/// d'Android et l'alerte d'iPhone, qui ne se retirent pas de la même façon.

/// Base factice : le client n'y touche pas pour ce qu'on vérifie ici.
class _BaseFactice implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final room = Room(
    id: RoomId('!sindri:rempart.test'),
    client: Client('test', database: _BaseFactice()),
  );

  final message = Event(
    type: EventTypes.Message,
    content: {'msgtype': 'm.text', 'body': 'On se voit jeudi ?'},
    room: room,
    eventId: EventId(r'$jeudi'),
    senderId: UserId('@sindri:rempart.test'),
    originServerTs: DateTime(2026, 12, 12),
  );

  for (final iphone in [false, true]) {
    final feuille = iphone ? "l'alerte d'iPhone" : 'la feuille Android';
    testWidgets('« Répondre » ouvre le clavier depuis $feuille', (t) async {
      await t.pumpWidget(_poser(message: message, iphone: iphone));

      // Rien d'ouvert avant : c'est le geste qui doit ouvrir le clavier.
      expect(t.testTextInput.isVisible, isFalse);

      await t.tap(find.text('Options du message'));
      await t.pumpAndSettle();
      await t.tap(find.text('Répondre'));
      await t.pumpAndSettle();

      // La citation est posée, et le champ est prêt à écrire.
      expect(find.text('On se voit jeudi ?'), findsOneWidget);
      final champ = t.widget<TextField>(find.byType(TextField));
      expect(champ.focusNode?.hasFocus, isTrue);
      expect(t.testTextInput.isVisible, isTrue);

      // Le clavier écrit bien dans ce champ, et non à côté.
      t.testTextInput.enterText('Jeudi me va');
      await t.pump();
      expect(champ.controller?.text, 'Jeudi me va');
    });
  }

  testWidgets("une citation remise par un brouillon n'ouvre rien",
      (t) async {
    // Le brouillon se restaure à l'ouverture de la conversation, sans que
    // personne n'ait demandé à écrire : le clavier mangerait la moitié de
    // l'écran qu'on vient d'ouvrir pour lire.
    await t.pumpWidget(_poser(message: message, brouillon: true));
    await t.pumpAndSettle();

    expect(find.text('On se voit jeudi ?'), findsOneWidget);
    final champ = t.widget<TextField>(find.byType(TextField));
    expect(champ.focusNode?.hasFocus, isFalse);
    expect(t.testTextInput.isVisible, isFalse);
  });

  testWidgets('sans nœud fourni, la barre garde le sien', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: RempartTheme.light,
        home: Scaffold(body: MessageInput(onSend: (_) {})),
      ),
    );
    await t.tap(find.byType(TextField));
    await t.pumpAndSettle();
    expect(t.testTextInput.isVisible, isTrue);
  });
}

Widget _poser({
  required Event message,
  bool brouillon = false,
  bool iphone = false,
}) =>
    MaterialApp(
      theme: RempartTheme.light,
      home: _Conversation(
        message: message,
        brouillon: brouillon,
        iphone: iphone,
      ),
    );

/// Le peu de l'écran de conversation qui tient le focus de la barre : le
/// message cité, la feuille d'options et son entrée « Répondre ».
class _Conversation extends StatefulWidget {
  const _Conversation({
    required this.message,
    this.brouillon = false,
    this.iphone = false,
  });

  final Event message;

  /// Citation remise par le brouillon, sans geste de l'utilisateur.
  final bool brouillon;

  /// Options dans une alerte Cupertino plutôt qu'une feuille Material.
  final bool iphone;

  @override
  State<_Conversation> createState() => _ConversationState();
}

class _ConversationState extends State<_Conversation> {
  final _saisie = TextEditingController();
  final _focusSaisie = FocusNode();
  Event? _replyTo;

  @override
  void initState() {
    super.initState();
    if (widget.brouillon) {
      _saisie.text = 'Jeudi me va';
      // Après coup, comme la recherche de l'événement cité dans la base.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _replyTo = widget.message);
      });
    }
  }

  @override
  void dispose() {
    _saisie.dispose();
    _focusSaisie.dispose();
    super.dispose();
  }

  void _setReplyTo(Event event) {
    setState(() => _replyTo = event);
    _focusSaisie.requestFocus();
  }

  void _repondre() {
    Navigator.pop(context);
    _setReplyTo(widget.message);
  }

  Future<void> _ouvrirOptions() async {
    if (widget.iphone) {
      await showCupertinoModalPopup<void>(
        context: context,
        builder: (context) => CupertinoActionSheet(
          actions: [
            CupertinoActionSheetAction(
              onPressed: _repondre,
              child: const Text('Répondre'),
            ),
          ],
        ),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => ListTile(
        title: const Text('Répondre'),
        onTap: _repondre,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Column(
          children: [
            Expanded(
              child: Center(
                child: TextButton(
                  onPressed: _ouvrirOptions,
                  child: const Text('Options du message'),
                ),
              ),
            ),
            MessageInput(
              onSend: (_) {},
              replyTo: _replyTo,
              onCancelReply: () => setState(() => _replyTo = null),
              controleur: _saisie,
              focusNode: _focusSaisie,
            ),
          ],
        ),
      );
}
