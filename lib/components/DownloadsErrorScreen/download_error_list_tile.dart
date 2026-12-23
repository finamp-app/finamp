import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:get_it/get_it.dart';
import 'package:finamp/l10n/app_localizations.dart';

import '../../models/finamp_models.dart';
import '../../services/downloads_service.dart';
import '../../services/process_artist.dart';
import '../album_image.dart';
import '../delete_prompts.dart';

class DownloadErrorListTile extends ConsumerWidget {
  const DownloadErrorListTile({super.key, required this.downloadTask, required this.state});

  final DownloadStub downloadTask;
  final DownloadItemState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isFailure = state == DownloadItemState.failed || state == DownloadItemState.syncFailed;
    final canDelete =
        isFailure &&
        downloadTask.type != DownloadItemType.image &&
        downloadTask.type != DownloadItemType.anchor &&
        ref.watch(GetIt.instance<DownloadsService>().statusProvider((downloadTask, null))).isRequired;
    return ListTile(
      leading: AlbumImage(item: downloadTask.baseItem),
      title: Text(downloadTask.name),
      subtitle: Text(
        state == DownloadItemState.syncFailed
            ? AppLocalizations.of(context)!.itemTypeSubtitle(downloadTask.baseItemType.name, "")
            : processArtist(downloadTask.baseItem?.albumArtist, context),
      ),
      trailing: canDelete
          ? IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: AppLocalizations.of(context)!.deleteFromTargetConfirmButton("device"),
              onPressed: () => askBeforeDeleteDownloadFromDevice(context, downloadTask),
            )
          : null,
    );
  }
}
