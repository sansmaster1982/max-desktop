#pragma once

#include <windows.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <deque>

class IncomingShare {
 public:
  static bool RelayToRunning();
  IncomingShare(flutter::BinaryMessenger* messenger, HWND window);
  ~IncomingShare();
  bool Receive(const COPYDATASTRUCT* packet);

 private:
  HWND window_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
  std::deque<flutter::EncodableList> pending_;
  bool failed_ = false;
};
