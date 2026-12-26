#ifndef RUNNER_FILE_LOCATION_H_
#define RUNNER_FILE_LOCATION_H_

#include <flutter/binary_messenger.h>

// Dart asks for files to be shown in Explorer here: a command line cannot name
// every path, as Explorer splits it at a comma.
void ShowFiles(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_FILE_LOCATION_H_
