import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/features/queue/view/queue_heads.dart';
import 'package:frontend/features/queue/view/queue_section.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';

/// The page of the Queue tab: QUEUE, how many tracks are to come and how long
/// they take, and the queue.
///
/// It opens with the row at the top that the state of the queue names, wherever
/// the frame has kept it. A queue other than the one the page showed last, and
/// that begins with its current track, opens at the title.
class QueuePage extends ConsumerWidget {
  const QueuePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final toCome = ref.watch(queueStateProvider(.tab).select(toComeLine));
    final queueId = ref.watch(
      queueStateProvider(.tab).select((state) => state.queueId),
    );
    return PageTemplate(
      PageSpec(
        title: PageTitle('Queue', lineBelow: toCome),
        start: const StartByBody(),
        listValue: queueId,
        body: [
          QueueSection(
            placement: .tab,
            topInset: MediaQuery.paddingOf(context).top,
          ),
        ],
      ),
    );
  }
}
