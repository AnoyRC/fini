import type { ErrorRequestHandler, RequestHandler } from "express";

/** An error the client is meant to see, with a stable code it can switch on. */
export class ApiError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }

  static badRequest(message: string): ApiError {
    return new ApiError(400, "bad_request", message);
  }

  static unauthorized(code: string, message: string): ApiError {
    return new ApiError(401, code, message);
  }
}

export const notFound: RequestHandler = (_request, _response, next) => {
  next(new ApiError(404, "not_found", "There is nothing at this address."));
};

export function errorHandler(log: (message: string, error: unknown) => void): ErrorRequestHandler {
  return (error, _request, response, _next) => {
    if (error instanceof ApiError) {
      response.status(error.status).json({ error: { code: error.code, message: error.message } });
      return;
    }
    // Body parser failures arrive as plain errors carrying a status.
    const status = typeof error?.status === "number" ? error.status : 500;
    if (status >= 400 && status < 500) {
      response.status(status).json({ error: { code: "bad_request", message: "The request could not be read." } });
      return;
    }
    log("unhandled error", error);
    response.status(500).json({ error: { code: "server_error", message: "Something went wrong on our side." } });
  };
}
