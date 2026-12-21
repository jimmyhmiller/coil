// Coil uses Darwin errno numbers for Wasm, including on Linux. Translate
// system errors by their Node code. Numeric host errno values can mean
// different things in the guest (e.g. Linux EAGAIN is Darwin EDEADLK).
const errors = [
  ['OK', 'Success'], // 0
  ['EPERM', 'Operation not permitted'],
  ['ENOENT', 'No such file or directory'],
  ['ESRCH', 'No such process'],
  ['EINTR', 'Interrupted system call'],
  ['EIO', 'Input/output error'],
  ['ENXIO', 'Device not configured'],
  ['E2BIG', 'Argument list too long'],
  ['ENOEXEC', 'Exec format error'],
  ['EBADF', 'Bad file descriptor'],
  ['ECHILD', 'No child processes'], // 10
  ['EDEADLK', 'Resource deadlock avoided'],
  ['ENOMEM', 'Cannot allocate memory'],
  ['EACCES', 'Permission denied'],
  ['EFAULT', 'Bad address'],
  ['ENOTBLK', 'Block device required'],
  ['EBUSY', 'Resource busy'],
  ['EEXIST', 'File exists'],
  ['EXDEV', 'Cross-device link'],
  ['ENODEV', 'Operation not supported by device'],
  ['ENOTDIR', 'Not a directory'], // 20
  ['EISDIR', 'Is a directory'],
  ['EINVAL', 'Invalid argument'],
  ['ENFILE', 'Too many open files in system'],
  ['EMFILE', 'Too many open files'],
  ['ENOTTY', 'Inappropriate ioctl for device'],
  ['ETXTBSY', 'Text file busy'],
  ['EFBIG', 'File too large'],
  ['ENOSPC', 'No space left on device'],
  ['ESPIPE', 'Illegal seek'],
  ['EROFS', 'Read-only file system'], // 30
  ['EMLINK', 'Too many links'],
  ['EPIPE', 'Broken pipe'],
  ['EDOM', 'Numerical argument out of domain'],
  ['ERANGE', 'Result too large'],
  ['EAGAIN', 'Resource temporarily unavailable'],
  ['EINPROGRESS', 'Operation now in progress'],
  ['EALREADY', 'Operation already in progress'],
  ['ENOTSOCK', 'Socket operation on non-socket'],
  ['EDESTADDRREQ', 'Destination address required'],
  ['EMSGSIZE', 'Message too long'], // 40
  ['EPROTOTYPE', 'Protocol wrong type for socket'],
  ['ENOPROTOOPT', 'Protocol not available'],
  ['EPROTONOSUPPORT', 'Protocol not supported'],
  ['ESOCKTNOSUPPORT', 'Socket type not supported'],
  ['ENOTSUP', 'Operation not supported'],
  ['EPFNOSUPPORT', 'Protocol family not supported'],
  ['EAFNOSUPPORT', 'Address family not supported by protocol family'],
  ['EADDRINUSE', 'Address already in use'],
  ['EADDRNOTAVAIL', 'Cannot assign requested address'],
  ['ENETDOWN', 'Network is down'], // 50
  ['ENETUNREACH', 'Network is unreachable'],
  ['ENETRESET', 'Network dropped connection on reset'],
  ['ECONNABORTED', 'Software caused connection abort'],
  ['ECONNRESET', 'Connection reset by peer'],
  ['ENOBUFS', 'No buffer space available'],
  ['EISCONN', 'Socket is already connected'],
  ['ENOTCONN', 'Socket is not connected'],
  ['ESHUTDOWN', 'Cannot send after socket shutdown'],
  ['ETOOMANYREFS', 'Too many references'],
  ['ETIMEDOUT', 'Operation timed out'], // 60
  ['ECONNREFUSED', 'Connection refused'],
  ['ELOOP', 'Too many levels of symbolic links'],
  ['ENAMETOOLONG', 'File name too long'],
  ['EHOSTDOWN', 'Host is down'],
  ['EHOSTUNREACH', 'No route to host'],
  ['ENOTEMPTY', 'Directory not empty'],
  ['EPROCLIM', 'Too many processes'],
  ['EUSERS', 'Too many users'],
  ['EDQUOT', 'Disc quota exceeded'],
  ['ESTALE', 'Stale file handle'], // 70
  ['EREMOTE', 'Too many levels of remote in path'],
  ['EBADRPC', 'RPC structure is bad'],
  ['ERPCMISMATCH', 'RPC version mismatch'],
  ['EPROGUNAVAIL', 'RPC program unavailable'],
  ['EPROGMISMATCH', 'Program version mismatch'],
  ['EPROCUNAVAIL', 'Bad procedure for program'],
  ['ENOLCK', 'No locks available'],
  ['ENOSYS', 'Function not implemented'],
  ['EFTYPE', 'Inappropriate file type or format'],
  ['EAUTH', 'Authentication error'], // 80
  ['ENEEDAUTH', 'Need authenticator'],
  ['EPWROFF', 'Device power is off'],
  ['EDEVERR', 'Device error'],
  ['EOVERFLOW', 'Value too large to be stored in data type'],
  ['EBADEXEC', 'Bad executable'],
  ['EBADARCH', 'Bad CPU type in executable'],
  ['ESHLIBVERS', 'Shared library version mismatch'],
  ['EBADMACHO', 'Malformed Mach-O file'],
  ['ECANCELED', 'Operation canceled'],
  ['EIDRM', 'Identifier removed'], // 90
  ['ENOMSG', 'No message of desired type'],
  ['EILSEQ', 'Illegal byte sequence'],
  ['ENOATTR', 'Attribute not found'],
  ['EBADMSG', 'Bad message'],
  ['EMULTIHOP', 'Multihop attempted'],
  ['ENODATA', 'No message available on STREAM'],
  ['ENOLINK', 'Link severed'],
  ['ENOSR', 'No STREAM resources'],
  ['ENOSTR', 'Not a STREAM'],
  ['EPROTO', 'Protocol error'], // 100
  ['ETIME', 'STREAM ioctl timeout'],
  ['EOPNOTSUPP', 'Operation not supported on socket'],
  ['ENOPOLICY', 'No such policy registered'],
  ['ENOTRECOVERABLE', 'State not recoverable'],
  ['EOWNERDEAD', 'Previous owner died'],
  ['EQFULL', 'Interface output queue is full'],
  ['ENOTCAPABLE', 'Capabilities insufficient'], // 107
];
export const errno = Object.freeze(Object.fromEntries(errors.map(([name], i) => [name, i])));

export function guestErrno(error) {
  switch (error.code) {
    case 'EWOULDBLOCK': return errno.EAGAIN;
    case 'EDEADLOCK': return errno.EDEADLK;
    case 'ERR_OUT_OF_RANGE': return errno.EOVERFLOW;
    case 'ERR_INVALID_ARG_VALUE': return errno.EINVAL;
    default: return Object.hasOwn(errno, error.code) ? errno[error.code] : errno.EIO;
  }
}

export function errorMessage(code) {
  return errors[code]?.[1] ?? 'Unknown error ' + code;
}
