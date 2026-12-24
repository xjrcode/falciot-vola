# Changelog

What changed in each version of Vola. The section of the version being built is published as the notes of its release.

## 1.8.0

- **Utilities.** A new window (Utilities menu, ⇧⌘U) for the small jobs around an API. It converts Base64, URLs, JSON strings, hexadecimal, HTML entities and Unix time; reads, verifies and signs JWTs; works out hashes and HMAC signatures; and makes UUIDs, random secrets and SSH keys. Nothing typed there leaves your Mac or is saved.
- **Hashes and HMAC.** MD5, SHA-1, SHA-256, SHA-384 and SHA-512 at once, of a text or of a file of any size. Paste the hash or the signature you were given, with its prefix or in a line of `shasum`, and Vola says whether it matches and with which algorithm.
- **From the Finder.** The service "Show Hash in Vola", in the context menu of a file, opens its hashes, also when Vola is closed.
- **Reading a JWT is not verifying it.** The page says that the signature is not verified until you give it a secret or a public key (PEM, JWK or JWKS), and then whether it is right.
- **Decode from a response.** The context menu on a JWT, JSON inside a text, Base64 or a percent-encoded value, in the body, a header, a cookie or the timeline, opens it decoded in Utilities.
- **JSON and plain text are shown whole, whatever their size.** Until now what was shown stopped at 2 MB. HTML, XML and YAML over 2 MB are still cut on screen, and say so. A JSON written as one endless line no longer holds the window up in Raw Data.
- **Dates explain themselves everywhere.** How long ago a date was, and the card with its moment in UTC and in your time zone, are now also in the headers, the cookies and the timeline, with HTTP dates such as `Wed, 21 Oct 2026 07:28:00 GMT`. The `Max-Age` of a cookie shows when it expires.

## 1.7.0

- **Find in the response.** ⌘F, or the magnifying glass in the bottom bar, opens a find bar over what the response shows. It looks for plain text or a regular expression, with or without telling capitals apart, paints every match, counts them ("3 of 41") and goes from one to the next with Return or ⌘G and back with Shift-Return or ⇧⌘G. Escape closes it.
- It is apart from the jq, JSONPath and XPath filter: it searches the text on screen, the filter's result when there is one, and changes neither the filter nor the response.
- It works in the body as text, in a rendered HTML page, in a PDF and in the Headers, Cookies and Timeline sections. Going to another section keeps what was typed and searches there. An image or a binary body has no text to search, and the button says so.
- A rendered page keeps its scripts off and loads nothing more to be searched. A PDF without text, such as a scan, says that it has none instead of "No matches".
- An expression that is not valid is said beside the field, and one that takes more than 5 seconds is stopped and said too. The find bar and what it looks for are remembered for each open tab.

## 1.6.8

- **New tabs.** Horizontal tabs share the width equally until they need to scroll, with the method before each title, the close button on hover and a "+" for a Quick Request that never scrolls away. Falciot Niu has the same tabs.
- **A clearer outline in the sidebar.** A collection's requests and folders sit under it, one level in from the collection's row, as a folder's do, instead of beside it, and each level is further in than before, so a request's name starts clearly right of its folder's.
- **New Collection from Swagger.** The sidebar's "+" menu, the collection picker and the File menu create a collection from a Swagger or OpenAPI address directly, besides Import Collections.
- The Swagger and OpenAPI reading is now shared with Falciot Niu (falciot-core 0.3.0). A NestJS document served below a gateway's prefix (`…/api/docs-json` with no servers) keeps that prefix in `base_url`, also when some routes are outside `/api`, and a document with an empty server list uses its address's root instead of leaving `base_url` empty. Updating a collection from its URL fills a `base_url` that was left empty.
- **Tabs say which collection they are from** when requests of more than one collection are open, in a quieter text after the name.

## 1.6.7

- **Follow the paging.** An OData answer with more pages (Business Central, Microsoft Graph: `@odata.nextLink`) shows "Next page", which reads the next one into the history, and "All pages", which follows every link to the end and joins all the rows into one answer. Microsoft discourages paging with `$skip` and `$top`; the server's own links are followed instead, only to the request's own server. Business Central's company and route discovery follows the same rules, now shared with Falciot Niu.
- **A module's row has its own buttons.** A GraphQL or Business Central module in the sidebar has a "+" that adds a request to it and a magic wand that opens its assistant. In a GraphQL module, what the assistant builds becomes a new operation of the module, ready to send and named after what it asks for. The schema is read first if it isn't there yet.
- Deleting the request or folder open in the active tab no longer switches the sidebar to another collection (that of the tab beside it). The sidebar stays where it was and shows the folder the item was in. Deleting a folder also closes the tabs of the requests it held.
- The sidebar button in the title bar is the app's own bare glyph in both looks: the system's glass circle was cut off at the top of the window.
- Faster with large Business Central catalogues: entity sets, actions and the actions bound to an entity are looked up by name instead of searched through, and environments with many variables merge faster.
- Sturdier against broken answers: a `$metadata` with repeated or malformed names, an OData page with a wrong count or next link, an unfinished JSONPath and impossible dates are refused instead of read half-way.
- Date reading and the date card, and Business Central's API families and `$metadata` reader, now come from falciot-core, the package Vola shares with Falciot Niu. Nothing changes in what they do.

## 1.6.6

- **The whole response history is kept.** Every response of a request's history (20 by default) is kept on disk, each one whole, and comes back when Vola opens again (until now only the last one did, cut at 5 MB). A History page in Settings sets the most it may take (1 GB by default, the oldest responses going first; 0 = no limit), how many days a response is kept (no limit by default) and the folder it lives in, shows how much it takes now, and clears it all. The history menu shows each response's size.
- A response too big to show whole says so at the top too, with a button to save it, and Copy copies the whole response instead of the cut text (which was not valid JSON). A response read back from the history, which keeps only its first 5 MB, says so, with the size that was received. Under the filter, a line says it reads the whole response, not only what is shown.
- Liquid Glass: tabs scrolled to an end no longer run past the edges of the tab strip's panel, nor rows past the tab column's.

## 1.6.5

- **A new look, shared with Falciot Niu.** Vola no longer has an accent colour: icons, selected rows, tabs and controls are grey, and colour is kept for what means something (methods, status, warnings, JSON and filters) and for each window's main button. Buttons, links and section selectors are the same in both apps, and read the same in a background window and whatever the accent colour of your Mac.
- Business Central: the values of `$filter`, `$orderby`, `$select` and `$expand` now suggest the fields of the entity the request addresses, taken from its `$metadata`. The list opens while you type and on Control+Space, follows relations (`paymentTerm/…`), and in `$filter` also offers the operators and functions.
- The assistant's `$filter` and `$orderby` fields (and the `$filter` of an expanded relation) suggest the same fields.
- Return now sends the request from any of its fields, also from a parameter or header value. A line break in those values is Option+Return (or Shift+Return, Control+Return).
- Business Central assistant: the field to add an extension's route moved to an "Advanced" button beside the API picker, so the first field on the left is the filter.
- The response filter suggests while you type: the fields and paths of the body shown, and jq's most used functions (JSONPath too, when the filter starts with `$`).
- Fixed the focus ring of the first parameter or header, which was cut off at the top.
- A folder or a module can give its requests query parameters, as it gives them headers (a Business Central module's `$schemaversion`, say): the request's Parameters tab lists the inherited ones, each of which can be left out of that request.
- The filters are coloured as they are typed: the response filter (jq and JSONPath) and the OData options of a Business Central request.
- In an OData `$filter`: `today`, `yesterday`, `tomorrow` and `now` write the date after a date field's comparison; an operator is found by its plain words (`equal` finds `eq`); `true` and `false` are offered for a yes/no field; fields, functions and each operator have their own badge; and the list asked for with Control+Space offers the variables and tags again, after the fields.
- Liquid Glass: with Glass panels on, the sidebar is a floating panel too, with rounded corners and no line between it and the content. The search field is easier to read in dark mode.
- **Dates explain themselves.** Rest the pointer on a date of a response and a small card says how long ago it was (or in how long it will be), the date in UTC and in your time zone, and its timestamp in seconds and milliseconds. A click on a line copies it. Beside each date, how long ago it was is also written in grey: it is not part of the text, so it is never selected or copied, and the Raw view does not have it.
- With the tabs on the side, a double-click on the empty part of the top rows (after the request's name, and the response's status row) zooms the window, as the rest of the title bar.
- Settings › Appearance: Liquid Glass comes right after the theme.
- Fixed the list of suggestions covering the text when a value grew by a line.
- Fixed a second caret staying in a field after leaving it with Tab.

## 1.6.4

- Faster with large collections and many open tabs: the tab strip and the request editor no longer search the whole collection for each tab every time something is drawn.

## 1.6.3

- **While a request is being sent** the response pane shows how long it has been waiting and how much of the answer has arrived, so a slow server can be told from a large answer. The status, time and size of the previous answer are no longer left on screen meanwhile.
- **A timeout per request.** The Settings tab of a request has its own Timeout (ms); empty, the general one applies. The token request of its OAuth 2.0 waits as long.
- A tab's context menu offers horizontal or vertical tabs, without opening Settings.
- When the connection is lost after a write has been sent (POST, PUT, PATCH, DELETE, a GraphQL mutation), the error says that the server may have applied it, so it is checked before sending it again.
- A request already being sent is not sent a second time by an assistant through MCP.
- OAuth 2.0: an answer that is an error, or has no usable token, is never kept as a token; the message gives the server's own error and no longer the body of the answer. A refresh token is kept when the renewal does not return a new one.
- Multipart bodies always go with the boundary they were built with, even when a Content-Type header was written by hand or inherited.
- Business Central: companies and routes are read to the last page when the server pages them, and routes that arrive after choosing another company are dropped.
- GraphQL modules: an error answer is not taken for a schema.
- Cancelling a request just as it starts no longer leaves it running.

## 1.6.2

- OAuth 2.0: after changing the client, the secret, the scope or the token's URL, the next request asks for a new token instead of sending the one it had until it expired. This also holds for the discovery of a Business Central module and the schema of a GraphQL module.
- Business Central: with a variable in the tenant, the environment or the company, each environment keeps its own companies and routes; switching environment no longer offers the companies of the previous one.
- Business Central assistant: choosing another API while one is still loading no longer shows the first one's entities, nor leaves the list empty.
- GraphQL modules: changing the URL while the schema is loading loads the schema of the new URL. Load Schema is off while a load runs.
- Large GraphQL schemas are saved without holding the window.

## 1.6.1

- The Settings window keeps one height, that of its General page, on every tab; Appearance, which has grown, scrolls inside it.

## 1.6.0

- **Liquid Glass, as an option.** Settings › Appearance › Glass panels draws the request and response bands and the tab column as floating glass panels, with glass lists in the Business Central assistant and the environments sheet. Off by default.
- **Business Central in the method menu.** Chosen on a request inside a Business Central module, it opens the assistant and fills that request in; elsewhere it makes a module around the request, ready for its tenant, environment and company.
- The method opens in a panel of the app's own, like the collection and environment choosers: every name keeps its colour and can be read on the highlighted row.
- The method's name is easier to read in dark mode.
- In the environment chooser, Manage Environments… takes the whole width of the row.

## 1.5.0

- **Business Central modules.** File › New Business Central Module (also in the sidebar's + menu) makes a folder that holds the connection to one Business Central environment: the tenant, the environment, the company and the credentials (OAuth 2.0 client credentials with Microsoft Entra, already set up: only the client id and secret are left to fill in). The requests inside are ordinary requests that use the module's variables, so changing the environment or the company on the module's page changes all of them. Sub-folders can go inside it, and requests can move in and out.
- **Companies and routes found by themselves.** When the module or one of its requests is opened, its companies are listed in the background, to pick one, and the API routes published in the environment are found once a company is chosen.
- **An assistant for Business Central requests.** It reads the `$metadata` of the standard API, an extension's API or the OData V4 web services, and writes the request you pick: list, get one, create, update, delete or call an action, with `$select`, `$filter`, `$top`, `$orderby` and `$expand`, a JSON body with the entity's fields, and `If-Match: *` where it is needed.
- In the assistant, every expanded relation has options of its own: its fields, a filter and the relations expanded inside it, up to three levels. Names are in alphabetical order, and long lists of fields have a filter.
- File › New GraphQL Module makes an empty GraphQL module (choosing GraphQL as a request's type still works).
- In a window too narrow for the request and the response side by side, the response goes below the request instead of squeezing it to a strip.
- A module's page scrolls when it is taller than the window.
- Collections with a Business Central module still open in Vola 1.4.1, as a plain folder that sends the same requests.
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
