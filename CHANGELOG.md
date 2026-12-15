# Changelog

What changed in each version of Vola. The section of the version being built is published as the notes of its release.

## 1.4.3

- **What's new, in the update window.** When an update is offered, its window lists the changes of that version and of every version since the one you have. This starts with the update after this one: the copy being replaced still hides the notes.

## 1.4.2

- Settings › MCP: Claude Code no longer stays on "needs update" after updating it. Recent versions of Claude Code hide the token they hold, so Vola could never see that it was the current one.

## 1.4.1

- **Hoppscotch workspaces in one go.** File › Import now takes the .zip that Hoppscotch writes when you export your workspaces: every collection comes in with its folders, requests, credentials and headers, and the workspace's environments are added to each collection.

## 1.4.0

- **GraphQL modules.** Choosing GraphQL in the method menu now makes a module: a folder that holds the endpoint's URL, its authentication and headers, and the queries, mutations and subscriptions that use them. Sub-folders can go inside it. Change the URL once on the module's page and every operation follows.
- **Your GraphQL requests move in by themselves.** Existing GraphQL requests are put into a module for each endpoint when a collection is opened or imported. What each request sends does not change. Credentials that came encrypted from another app are asked for once, on the module, not once per request.
- **The schema loads itself.** A module's schema is fetched in the background the first time you open it or one of its operations, and it is shared by all of them.
- Operations show what they are in the sidebar: QRY, MUT or SUB.
- The variables of a GraphQL operation, and its RAW body, are coloured as JSON. Variables another app saved as text are read as the object they are.

## 1.3.2

- **Expand or collapse all folders.** A button at the end of the sidebar's "Requests" header opens every folder of the collection, or closes them all.
- **Collections by last use.** The menu beside the collection search can list the collections you opened most recently first, instead of by group and name.
- **Import from a URL.** An OpenAPI or Swagger document can be imported from its address, and the collection can be given a name there (otherwise it takes the document's title). The imported collection opens at once.
- **Collections that stay up to date.** A collection imported from a URL remembers it. Each time it is opened, the document is downloaded again in the background and new endpoints are added to it; your own changes are never touched. Endpoints that were removed are listed, and you choose whether to delete their requests. The address, "Update from URL" and "Stop Following URL" are in the collection's page and its menu.

## 1.3.1

- **Clearer panels.** The request header, the response's status line with its tabs, and the bar under the response are now drawn on a grey surface, so each area is easier to tell apart. Buttons and pop-ups on it are light keys.
- In dark mode the request editor uses the same background as the response.

## 1.3.0

- **Collection groups.** A collection can belong to a group. The collection picker shows the group, orders and searches by it, and can filter to one group.
- **Import from Hoppscotch.** Collections and environments exported from Hoppscotch can be imported, alongside the other formats.
- The PATCH badge is readable on light backgrounds.
