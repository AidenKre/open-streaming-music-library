/// What the person does on the Deletions page.
abstract interface class DeletionsCommands {
  /// Shows the tracks of a deletion that is not among the receipts yet.
  void openNotInReceipts(String id);

  /// Shows the tracks of a receipt, which are read from the server unless the
  /// names in its row were.
  void openReceipt(String id);

  /// Hides the tracks of a deletion in either part.
  void closeDetails(String id);

  /// Reads the tracks of an open receipt again after that failed.
  void pressDetailsTryAgain(String id);

  /// Takes a deletion that did not go well out of the notifications for good.
  /// Its row stays.
  void pressDismiss(String id);

  /// Asks for the next page of receipts. Ignored while a page is being read
  /// and after one that failed, which only [pressTryAgain] asks for again.
  void loadMore();

  /// Reads again the page of receipts that could not be read.
  void pressTryAgain();
}
