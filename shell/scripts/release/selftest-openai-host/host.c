// Step 15b's fixture native messaging host (security PRE-openai-native-host.md, self-test step):
// never OpenAI's. It answers one message with {"pong":true} (13 bytes, the length first,
// little-endian). Built by ../selftest-openai-host.sh, outside Darni, before the self-test starts.
#include <stdio.h>
#include <unistd.h>
int main(void) {
  unsigned char length[4];
  if (read(0, length, 4) != 4) return 1;
  const char answer[] = "{\"pong\":true}";
  unsigned int n = sizeof(answer) - 1;
  unsigned char out[4] = {n & 255, (n >> 8) & 255, (n >> 16) & 255, n >> 24};
  write(1, out, 4);
  write(1, answer, n);
  return 0;
}
