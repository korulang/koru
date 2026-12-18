import 'dart:typed_data';

int listSieve(int limit) {
  final composite = List.filled(limit + 1, false);
  var count = 0;
  for (var i = 2; i <= limit; i++) {
    if (composite[i]) continue;
    count++;
    for (var j = i + i; j <= limit; j += i) {
      composite[j] = true;
    }
  }
  return count;
}

int byteSieve(int limit) {
  final composite = Uint8List(limit + 1);
  var count = 0;
  for (var i = 2; i <= limit; i++) {
    if (composite[i] != 0) continue;
    count++;
    for (var j = i + i; j <= limit; j += i) {
      composite[j] = 1;
    }
  }
  return count;
}

void main() {
  for (var i = 0; i < 4; i++) {
    print(listSieve(4000000));
    print(byteSieve(4000000));
  }
}
