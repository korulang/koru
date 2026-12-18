import 'sum.dart' show runSum;

void main(List<String> args) {
  runSum(args, (a, b) {
    final pair = (a, b);
    return pair.$1 + pair.$2;
  });
}
