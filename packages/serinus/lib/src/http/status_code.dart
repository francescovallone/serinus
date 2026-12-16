/// RFC 9110 §15 HTTP response status code represented as a zero-allocation
/// extension type over [int].
extension type const StatusCode._(int code) {
  /// Creates a [StatusCode] validated to be within the RFC 9110 3-digit range
  /// (`100..599`).
  factory StatusCode(int code) {
    if (code < 100 || code > 599) {
      throw RangeError.range(code, 100, 599, 'code');
    }
    return StatusCode._(code);
  }

  // 1xx Informational
  static const StatusCode continue_ = StatusCode._(100);
  static const StatusCode switchingProtocols = StatusCode._(101);
  static const StatusCode earlyHints = StatusCode._(103);

  // 2xx Successful
  static const StatusCode ok = StatusCode._(200);
  static const StatusCode created = StatusCode._(201);
  static const StatusCode accepted = StatusCode._(202);
  static const StatusCode nonAuthoritativeInformation = StatusCode._(203);
  static const StatusCode noContent = StatusCode._(204);
  static const StatusCode resetContent = StatusCode._(205);
  static const StatusCode partialContent = StatusCode._(206);

  // 3xx Redirection
  static const StatusCode multipleChoices = StatusCode._(300);
  static const StatusCode movedPermanently = StatusCode._(301);
  static const StatusCode found = StatusCode._(302);
  static const StatusCode seeOther = StatusCode._(303);
  static const StatusCode notModified = StatusCode._(304);
  static const StatusCode temporaryRedirect = StatusCode._(307);
  static const StatusCode permanentRedirect = StatusCode._(308);

  // 4xx Client Error
  static const StatusCode badRequest = StatusCode._(400);
  static const StatusCode unauthorized = StatusCode._(401);
  static const StatusCode paymentRequired = StatusCode._(402);
  static const StatusCode forbidden = StatusCode._(403);
  static const StatusCode notFound = StatusCode._(404);
  static const StatusCode methodNotAllowed = StatusCode._(405);
  static const StatusCode notAcceptable = StatusCode._(406);
  static const StatusCode proxyAuthenticationRequired = StatusCode._(407);
  static const StatusCode requestTimeout = StatusCode._(408);
  static const StatusCode conflict = StatusCode._(409);
  static const StatusCode gone = StatusCode._(410);
  static const StatusCode lengthRequired = StatusCode._(411);
  static const StatusCode preconditionFailed = StatusCode._(412);
  static const StatusCode contentTooLarge = StatusCode._(413);
  static const StatusCode uriTooLong = StatusCode._(414);
  static const StatusCode unsupportedMediaType = StatusCode._(415);
  static const StatusCode rangeNotSatisfiable = StatusCode._(416);
  static const StatusCode expectationFailed = StatusCode._(417);
  static const StatusCode misdirectedRequest = StatusCode._(421);
  static const StatusCode unprocessableContent = StatusCode._(422);
  static const StatusCode upgradeRequired = StatusCode._(426);
  static const StatusCode preconditionRequired = StatusCode._(428);
  static const StatusCode tooManyRequests = StatusCode._(429);
  static const StatusCode requestHeaderFieldsTooLarge = StatusCode._(431);
  static const StatusCode unavailableForLegalReasons = StatusCode._(451);

  // 5xx Server Error
  static const StatusCode internalServerError = StatusCode._(500);
  static const StatusCode notImplemented = StatusCode._(501);
  static const StatusCode badGateway = StatusCode._(502);
  static const StatusCode serviceUnavailable = StatusCode._(503);
  static const StatusCode gatewayTimeout = StatusCode._(504);
  static const StatusCode httpVersionNotSupported = StatusCode._(505);

  bool get isInformational => code >= 100 && code < 200;
  bool get isSuccess => code >= 200 && code < 300;
  bool get isRedirect => code >= 300 && code < 400;
  bool get isClientError => code >= 400 && code < 500;
  bool get isServerError => code >= 500 && code < 600;

  /// RFC 9110 §6.4.1 / RFC 9112 §6.3: responses that MUST NOT contain a
  /// message body.
  bool get forbidsBody => isInformational || code == 204 || code == 304;

  /// Standard RFC 9110 reason phrase for this status code.
  String get reasonPhrase => switch (code) {
    100 => 'Continue',
    101 => 'Switching Protocols',
    103 => 'Early Hints',
    200 => 'OK',
    201 => 'Created',
    202 => 'Accepted',
    203 => 'Non-Authoritative Information',
    204 => 'No Content',
    205 => 'Reset Content',
    206 => 'Partial Content',
    300 => 'Multiple Choices',
    301 => 'Moved Permanently',
    302 => 'Found',
    303 => 'See Other',
    304 => 'Not Modified',
    307 => 'Temporary Redirect',
    308 => 'Permanent Redirect',
    400 => 'Bad Request',
    401 => 'Unauthorized',
    402 => 'Payment Required',
    403 => 'Forbidden',
    404 => 'Not Found',
    405 => 'Method Not Allowed',
    406 => 'Not Acceptable',
    407 => 'Proxy Authentication Required',
    408 => 'Request Timeout',
    409 => 'Conflict',
    410 => 'Gone',
    411 => 'Length Required',
    412 => 'Precondition Failed',
    413 => 'Content Too Large',
    414 => 'URI Too Long',
    415 => 'Unsupported Media Type',
    416 => 'Range Not Satisfiable',
    417 => 'Expectation Failed',
    421 => 'Misdirected Request',
    422 => 'Unprocessable Content',
    426 => 'Upgrade Required',
    428 => 'Precondition Required',
    429 => 'Too Many Requests',
    431 => 'Request Header Fields Too Large',
    451 => 'Unavailable For Legal Reasons',
    500 => 'Internal Server Error',
    501 => 'Not Implemented',
    502 => 'Bad Gateway',
    503 => 'Service Unavailable',
    504 => 'Gateway Timeout',
    505 => 'HTTP Version Not Supported',
    _ => 'HTTP $code',
  };
}
