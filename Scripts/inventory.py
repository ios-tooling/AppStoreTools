"""Generate the API inventory from Apple's extracted OpenAPI JSON file."""
import csv
import json
import sys

# Query parameters and includes used by AppStoreClient.
requests = {
    "/v1/apps": {"filter[bundleId]"},
    "/v1/apps/{id}/appStoreVersions": {"filter[platform]", "filter[versionString]", "include"},
    "/v1/appStoreVersions/{id}/appStoreVersionLocalizations": set(),
}


def inventory(spec):
    for path, required in requests.items():
        operation = spec["paths"][path]["get"]
        params = {item["name"]: item for item in operation.get("parameters", [])}
        if operation.get("deprecated") or not required.issubset(params):
            raise ValueError(f"Review GET {path} for API changes")
        if "include" in required and "build" not in params["include"]["schema"]["items"]["enum"]:
            raise ValueError("Version endpoint no longer includes builds")

    seen = set()
    for path, entry in spec["paths"].items():
        for method, operation in entry.items():
            if method not in {"get", "post", "put", "patch", "delete", "options", "head", "trace"}:
                continue
            identifier = operation["operationId"]
            if identifier in seen:
                raise ValueError(f"Duplicate operation ID {identifier}")
            seen.add(identifier)
            media = {mime for response in operation["responses"].values()
                     for mime in response.get("content", {}) if mime != "application/json"}
            yield [spec["info"]["version"], "|".join(operation["tags"]), method.upper(), path,
                   identifier, str(operation.get("deprecated", False)).lower(), "|".join(sorted(media))]


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as source:
        rows = sorted(inventory(json.load(source)))
    writer = csv.writer(sys.stdout)
    writer.writerow(["specVersion", "tags", "method", "path", "operationId", "deprecated",
                     "additionalResponseMediaTypes"])
    writer.writerows(rows)
