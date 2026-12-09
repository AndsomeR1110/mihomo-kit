using System;
using System.ServiceProcess;
// No files, no sockets, no work: native SCM lifecycle fixture, not the real core.
sealed class Dummy : ServiceBase {
  private Dummy(string n) { ServiceName = n; AutoLog = false; CanStop = true; }
  static void Main(string[] args) {
    if (args.Length != 1 || !System.Text.RegularExpressions.Regex.IsMatch(args[0], @"^DotBench[0-9]+$")) Environment.Exit(2);
    ServiceBase.Run(new Dummy(args[0]));
  }
}
