extern long coil_said(long);
long runtime_callback(long n) { return coil_said(n) + 1; }
long plain(long n) { return n * 2; }
