void main(List<String> args) => runSum(args, (a, b) => a + b);

void runSum(List<String> args, int Function(int, int) add) {
  var value = int.parse(args.single);
  for (var i = 0; i < 4000000; i++) {
    value = add((value * 31) & 0x7fffffff, i) & 0x7fffffff;
  }
  print(value);
}
