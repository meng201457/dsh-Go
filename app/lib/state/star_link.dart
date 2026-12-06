// The project's page on GitHub, opened from 关于 and the update sheet. The star
// prompt's dialog is gone; the link it used to offer stays.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../update/update_config.dart' show updateRepo;

final starProjectPage = Uri.https('github.com', '/$updateRepo');

/// Opens a link in the browser; false when there is no browser.
final starLinkOpenerProvider = Provider<Future<bool> Function(Uri)>(
  (ref) => (uri) => launchUrl(uri, mode: LaunchMode.externalApplication).catchError((_) => false),
);
