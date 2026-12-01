import 'package:flutter/material.dart';

import '../../models/db/server.dart';
import '../screens/add_server.dart';
import '../screens/manage_servers.dart';
import '../tv/screens/manage_servers.dart';

Future<Server?> addSavedInstance(BuildContext context,
        {required bool television}) =>
    AddServerScreen.openSetup(context, television: television);

Future<void> openSavedInstances(BuildContext context,
        {required bool television}) =>
    Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => television
            ? const TvSettingsManageServersScreen()
            : const ManageServersScreen()));
