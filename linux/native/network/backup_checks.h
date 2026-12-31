#pragma once

class QDialog;
class QWidget;

namespace videre {
class Accounts;
class Store;
class Transport;

QDialog *showBackupChecks(Accounts &accounts, Store &store, Transport &transport, QWidget *parent);

}
