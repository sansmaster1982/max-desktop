#ifndef RUNNER_MAXIM_ATTACHMENTS_H_
#define RUNNER_MAXIM_ATTACHMENTS_H_

#include <windows.h>
#include <shellapi.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

class MaximAttachments {
 public:
  MaximAttachments(flutter::BinaryMessenger* messenger, HWND window);
  ~MaximAttachments();
  void Drop(HDROP data);

 private:
  HWND window_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
};

#endif
