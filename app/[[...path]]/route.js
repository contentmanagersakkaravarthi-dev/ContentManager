// The shared HTTP handler owns authentication, cache controls and method handling.
import { handleRequest } from "../../server/app.mjs";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const maxDuration = 30;

function dispatch(request) {
  return handleRequest(request);
}

export {
  dispatch as GET, dispatch as HEAD, dispatch as POST, dispatch as PATCH,
  dispatch as PUT, dispatch as DELETE, dispatch as OPTIONS,
};
