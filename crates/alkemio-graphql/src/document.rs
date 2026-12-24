// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::{
    AlkemioLinkTarget, DocumentCan, DocumentCard, DocumentId, DocumentInfo, DocumentKind,
    DocumentRef, DomainError, DomainResult, ResolvedDocumentTarget, RoomId,
    resolve_same_origin_url,
};
use reqwest::StatusCode;
use serde::Deserialize;
use serde_json::json;
use url::Url;
use uuid::Uuid;

use crate::AlkemioGraphqlClient;

const DOCUMENT_FIELDS: &str = "
fragment NativeDocument on Document {
    id url docType engine updatedAt draftExpiresAt
    about { displayName }
    preview { url }
    contentFile { id url mime size }
    can { read edit rename delete share sign }
}
";

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct About {
    #[serde(default)]
    display_name: Option<String>,
}

impl About {
    fn non_empty_name(self) -> Option<String> {
        self.display_name
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
    }
}

#[derive(Deserialize)]
struct Preview {
    url: Option<String>,
}

#[derive(Deserialize)]
struct ContentFile {
    url: Option<String>,
    mime: Option<String>,
    size: Option<i64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Document {
    id: DocumentId,
    url: Option<String>,
    doc_type: String,
    engine: String,
    about: Option<About>,
    preview: Option<Preview>,
    content_file: Option<ContentFile>,
    updated_at: String,
    draft_expires_at: Option<String>,
    can: DocumentCan,
}

impl Document {
    fn into_resolved_target(
        self,
        endpoint: &Url,
        context: Option<String>,
        fallback_title: Option<String>,
        fallback_url: Option<String>,
        discussion_room_id: Option<RoomId>,
    ) -> Option<ResolvedDocumentTarget> {
        if !self.can.read {
            return None;
        }
        let kind = DocumentKind::from_engine_and_type(&self.engine, &self.doc_type)?;
        let title = self
            .about
            .and_then(About::non_empty_name)
            .or_else(|| fallback_title.filter(|t| !t.trim().is_empty()))
            .unwrap_or_else(|| kind.default_title().to_string());
        let url = self
            .url
            .or(fallback_url)
            .and_then(|u| resolve_same_origin_url(&u, endpoint.as_str()));
        let preview_url = self
            .preview
            .and_then(|p| p.url)
            .and_then(|u| resolve_same_origin_url(&u, endpoint.as_str()));
        let (content_file_url, content_file_mime, content_file_size) = match self.content_file {
            Some(cf) => (
                cf.url
                    .and_then(|u| resolve_same_origin_url(&u, endpoint.as_str())),
                cf.mime,
                cf.size.and_then(|s| u64::try_from(s).ok()),
            ),
            None => (None, None, None),
        };
        Some(ResolvedDocumentTarget {
            id: self.id,
            kind,
            title,
            url,
            preview_url,
            context,
            discussion_room_id,
            can_read: self.can.read,
            can_edit: self.can.edit,
            content_file_url,
            content_file_mime,
            content_file_size,
        })
    }
}

#[derive(Deserialize)]
#[serde(tag = "__typename")]
enum Node {
    Document(Box<Document>),
    Post {
        content: Option<Content>,
    },
    #[serde(other)]
    Other,
}

#[derive(Deserialize)]
#[serde(tag = "__typename")]
enum Content {
    DocumentContent {
        document: Box<Document>,
    },
    #[serde(other)]
    Other,
}

impl Node {
    fn document(self) -> Option<Document> {
        match self {
            Self::Document(document)
            | Self::Post {
                content: Some(Content::DocumentContent { document }),
            } => Some(*document),
            _ => None,
        }
    }
}

impl AlkemioGraphqlClient {
    pub async fn collab_document(&self, lookup: DocumentRef) -> DomainResult<Option<DocumentInfo>> {
        let (doc, context) = match lookup {
            DocumentRef::Id(id) => {
                let query = format!(
                    "query NativeDocumentById($id: UUID!) {{
                    node(id: $id) {{ __typename ...NativeDocument }}
                }} {DOCUMENT_FIELDS}"
                );
                #[derive(Deserialize)]
                struct Data {
                    node: Option<Node>,
                }
                let data: Data = self.execute(&query, json!({"id": id})).await?;
                (data.node.and_then(Node::document), None)
            }
            DocumentRef::Path(path) => {
                let query = format!("query NativeDocumentByUrl($url: String!) {{
                    resolve(url: $url) {{
                        remainder
                        space {{ about {{ displayName }} }}
                        node {{
                            __typename ...NativeDocument
                            ... on Post {{ content {{ __typename ... on DocumentContent {{ document {{ ...NativeDocument }} }} }} }}
                        }}
                    }}
                }} {DOCUMENT_FIELDS}");
                #[derive(Deserialize)]
                struct Space {
                    about: About,
                }
                #[derive(Deserialize)]
                struct Resolve {
                    remainder: Vec<String>,
                    node: Option<Node>,
                    space: Option<Space>,
                }
                #[derive(Deserialize)]
                struct Data {
                    resolve: Resolve,
                }
                let Data { resolve } = self.execute(&query, json!({"url": path})).await?;
                let node = resolve
                    .remainder
                    .is_empty()
                    .then_some(resolve.node)
                    .flatten();
                (
                    node.and_then(Node::document),
                    resolve.space.and_then(|space| space.about.non_empty_name()),
                )
            }
        };
        Ok(doc.and_then(|doc| {
            let kind = DocumentKind::from_engine_and_type(&doc.engine, &doc.doc_type)
                .filter(|k| k.is_yjs_collab())?;
            doc.can.read.then(|| DocumentInfo {
                card: DocumentCard {
                    id: doc.id,
                    kind,
                    title: doc
                        .about
                        .and_then(About::non_empty_name)
                        .unwrap_or_default(),
                    url: doc
                        .url
                        .and_then(|url| resolve_same_origin_url(&url, self.endpoint.as_str())),
                    preview_url: doc
                        .preview
                        .and_then(|preview| preview.url)
                        .and_then(|url| resolve_same_origin_url(&url, self.endpoint.as_str())),
                    context,
                },
                can: doc.can,
                updated_at: doc.updated_at,
                draft_expires_at: doc.draft_expires_at,
            })
        }))
    }

    /// Resolves any readable Alkemio document (Memo, Whiteboard, Collabora Office, or PDF) by UUID
    /// into a unified [`ResolvedDocumentTarget`], including `contentFile` for native PDF download.
    pub async fn resolve_document_target(
        &self,
        id: DocumentId,
    ) -> DomainResult<Option<ResolvedDocumentTarget>> {
        let query = format!(
            "query NativeResolveDocumentTarget($id: UUID!) {{
                node(id: $id) {{ __typename ...NativeDocument }}
            }} {DOCUMENT_FIELDS}"
        );
        #[derive(Deserialize)]
        struct Data {
            node: Option<Node>,
        }
        let data: Data = self.execute(&query, json!({"id": id})).await?;
        let Some(doc) = data.node.and_then(Node::document) else {
            return Ok(None);
        };
        Ok(doc.into_resolved_target(&self.endpoint, None, None, None, None))
    }

    /// Resolves any same-origin Alkemio path (Space, Post, standalone Document, or DocumentContent Post)
    /// via `Query.resolve(url:)` in a single GraphQL request.
    pub async fn resolve_alkemio_link(
        &self,
        path: &str,
    ) -> DomainResult<Option<AlkemioLinkTarget>> {
        let query = format!(
            "query NativeResolveAlkemioLink($url: String!) {{
                resolve(url: $url) {{
                    remainder
                    state
                    space {{ id about {{ displayName }} }}
                    node {{
                        __typename
                        ...NativeDocument
                        ... on Post {{
                            id
                            url
                            postAbout: about {{ displayName }}
                            room {{ id }}
                            content {{
                                __typename
                                ... on DocumentContent {{
                                    document {{ ...NativeDocument }}
                                }}
                            }}
                        }}
                        ... on Space {{
                            id
                            url
                            spaceAbout: about {{ displayName }}
                        }}
                    }}
                }}
            }} {DOCUMENT_FIELDS}"
        );

        #[derive(Deserialize)]
        struct RoomIdOnly {
            id: Uuid,
        }
        #[derive(Deserialize)]
        struct SpaceBrief {
            id: Uuid,
            about: Option<About>,
        }
        #[derive(Deserialize)]
        #[serde(tag = "__typename")]
        enum LinkNode {
            Document(Box<Document>),
            Post {
                id: Uuid,
                url: Option<String>,
                #[serde(rename = "postAbout")]
                about: Option<About>,
                room: Option<RoomIdOnly>,
                content: Option<Content>,
            },
            Space {
                id: Uuid,
                url: Option<String>,
                #[serde(rename = "spaceAbout")]
                about: Option<About>,
            },
            #[serde(other)]
            Other,
        }
        #[derive(Deserialize)]
        struct Resolve {
            #[serde(default)]
            remainder: Vec<String>,
            state: Option<String>,
            node: Option<LinkNode>,
            space: Option<SpaceBrief>,
        }
        #[derive(Deserialize)]
        struct Data {
            resolve: Option<Resolve>,
        }

        let data: Data = self.execute(&query, json!({ "url": path })).await?;
        let Some(resolve) = data.resolve else {
            return Ok(None);
        };
        if !resolve.remainder.is_empty()
            || resolve
                .state
                .as_deref()
                .is_some_and(|s| !s.eq_ignore_ascii_case("OK"))
        {
            return Ok(None);
        }
        let space_id = resolve.space.as_ref().map(|s| s.id);
        let space_context = resolve
            .space
            .and_then(|s| s.about)
            .and_then(About::non_empty_name);

        let Some(node) = resolve.node else {
            return Ok(None);
        };
        match node {
            LinkNode::Document(doc) => Ok(doc
                .into_resolved_target(&self.endpoint, space_context, None, None, None)
                .map(|target| AlkemioLinkTarget::Document { target })),
            LinkNode::Post {
                id,
                url,
                about,
                room,
                content,
            } => {
                let post_title = about.and_then(About::non_empty_name);
                let post_url = url
                    .as_deref()
                    .and_then(|u| resolve_same_origin_url(u, self.endpoint.as_str()));
                let discussion_room_id = room.map(|r| RoomId(r.id));
                if let Some(Content::DocumentContent { document }) = content
                    && let Some(target) = document.into_resolved_target(
                        &self.endpoint,
                        space_context,
                        post_title.clone(),
                        post_url.clone(),
                        discussion_room_id,
                    )
                {
                    return Ok(Some(AlkemioLinkTarget::Document { target }));
                }
                Ok(Some(AlkemioLinkTarget::Post {
                    space_id,
                    post_id: id,
                    title: post_title,
                    url: post_url,
                }))
            }
            LinkNode::Space { id, url, about } => Ok(Some(AlkemioLinkTarget::Space {
                space_id: id,
                title: about.and_then(About::non_empty_name),
                url: url
                    .as_deref()
                    .and_then(|u| resolve_same_origin_url(u, self.endpoint.as_str())),
            })),
            LinkNode::Other => Ok(None),
        }
    }

    pub async fn rename_collab_document(&self, id: DocumentId, title: &str) -> DomainResult<()> {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            update_document: Renamed,
        }
        #[derive(Deserialize)]
        struct Renamed {
            id: DocumentId,
        }
        let data: Data = self.execute(
            "mutation NativeRenameDocument($id: UUID!, $about: UpdateAboutInput!) { updateDocument(id: $id, about: $about) { id } }",
            json!({"id": id, "about": {"displayName": title}}),
        ).await?;
        if data.update_document.id != id {
            return Err(DomainError::Protocol(
                "rename returned a different document".into(),
            ));
        }
        Ok(())
    }

    pub async fn delete_collab_document(&self, id: DocumentId) -> DomainResult<()> {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            delete_document: Deleted,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Deleted {
            deleted_id: DocumentId,
        }
        let data: Data = self.execute(
            "mutation NativeDeleteDocument($id: UUID!) { deleteDocument(id: $id) { deletedId } }",
            json!({"id": id}),
        ).await?;
        if data.delete_document.deleted_id != id {
            return Err(DomainError::Protocol(
                "delete returned a different document".into(),
            ));
        }
        Ok(())
    }

    pub async fn renew_collab_draft(&self, id: DocumentId) -> DomainResult<()> {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            open_document: DraftSession,
        }
        #[derive(Deserialize)]
        struct DraftSession {
            kind: String,
        }
        let data: Data = self
            .execute(
                "mutation NativeRenewCollabDraft($id: UUID!) { openDocument(id: $id) { kind } }",
                json!({"id": id}),
            )
            .await?;
        if data.open_document.kind != "COLLAB" {
            return Err(DomainError::Protocol(
                "document is not a collaboration draft".into(),
            ));
        }
        Ok(())
    }

    pub async fn memo_pdf(&self, id: DocumentId) -> DomainResult<Vec<u8>> {
        self.document_pdf(id).await
    }

    /// The document service selects the renderer for the persisted document.
    pub async fn document_pdf(&self, id: DocumentId) -> DomainResult<Vec<u8>> {
        let url = self
            .endpoint
            .join(&format!("/api/private/rest/document/{}/pdf", id.0))
            .map_err(|_| DomainError::InvalidConfig("invalid PDF endpoint".into()))?;
        self.fetch_verified_pdf_from_url(url, true).await
    }

    /// Downloads an uploaded PDF `Document.contentFile.url` over same-origin authenticated HTTP
    /// (`Authorization: Bearer`, never `?access_token=`), validating `application/pdf` & `%PDF-`.
    pub async fn download_document_pdf_file(
        &self,
        content_file_url: &str,
    ) -> DomainResult<Vec<u8>> {
        let Some(resolved) = resolve_same_origin_url(content_file_url, self.endpoint.as_str())
        else {
            return Err(DomainError::Protocol(
                "PDF contentFile URL failed same-origin validation".into(),
            ));
        };
        let url = Url::parse(&resolved)
            .map_err(|_| DomainError::InvalidConfig("invalid PDF file URL".into()))?;
        self.fetch_verified_pdf_from_url(url, false).await
    }

    async fn fetch_verified_pdf_from_url(
        &self,
        url: Url,
        is_generated_export: bool,
    ) -> DomainResult<Vec<u8>> {
        let token = self.tokens.access_token().await?;
        let send = |token: String| self.http.get(url.clone()).bearer_auth(token).send();
        let network =
            |_: reqwest::Error| DomainError::Network("document PDF request failed".into());
        let mut response = send(token.clone()).await.map_err(network)?;
        if response.status() == StatusCode::UNAUTHORIZED {
            response = send(self.tokens.refresh_rejected(&token).await?)
                .await
                .map_err(network)?;
        }
        if response.url().origin() != url.origin() {
            return Err(DomainError::Protocol(
                "document PDF redirected to a different origin".into(),
            ));
        }
        match response.status() {
            StatusCode::OK => {
                let mime = response
                    .headers()
                    .get(reqwest::header::CONTENT_TYPE)
                    .and_then(|value| value.to_str().ok())
                    .and_then(|value| value.split(';').next());
                if !mime.is_some_and(|value| value.trim().eq_ignore_ascii_case("application/pdf")) {
                    return Err(DomainError::Protocol(
                        "document PDF response has an unexpected content type".into(),
                    ));
                }
                let bytes = response.bytes().await.map_err(network)?;
                if !bytes.starts_with(b"%PDF-") {
                    return Err(DomainError::Protocol(
                        "document PDF response has an invalid signature".into(),
                    ));
                }
                Ok(bytes.to_vec())
            }
            StatusCode::UNPROCESSABLE_ENTITY if is_generated_export => {
                Err(DomainError::MemoPdfTooLarge)
            }
            status
                if status.is_server_error()
                    || matches!(
                        status,
                        StatusCode::REQUEST_TIMEOUT | StatusCode::TOO_MANY_REQUESTS
                    ) =>
            {
                Err(DomainError::Unavailable(format!(
                    "document PDF service returned HTTP {status}"
                )))
            }
            StatusCode::UNAUTHORIZED => Err(DomainError::Unauthenticated(
                "document PDF authorization failed".into(),
            )),
            StatusCode::FORBIDDEN => {
                Err(DomainError::Forbidden("document PDF access denied".into()))
            }
            StatusCode::NOT_FOUND => {
                Err(DomainError::NotFound("document PDF is unavailable".into()))
            }
            status => Err(DomainError::Protocol(format!(
                "unexpected document PDF HTTP status {status}"
            ))),
        }
    }
}

impl AlkemioGraphqlClient {
    /// Board assets use the file service's verdict-protected REST route. An
    /// omitted size selects the original because `original` is not a tier.
    pub async fn board_image(
        &self,
        id: uuid::Uuid,
        size: alkemio_domain::BoardImageSize,
    ) -> DomainResult<Vec<u8>> {
        Ok(self.board_image_with_type(id, size).await?.1)
    }

    pub async fn board_image_with_type(
        &self,
        id: uuid::Uuid,
        size: alkemio_domain::BoardImageSize,
    ) -> DomainResult<(String, Vec<u8>)> {
        use alkemio_domain::BoardImageSize;
        let mut url = self
            .endpoint
            .join(&format!("/api/files/{id}"))
            .map_err(|_| DomainError::InvalidConfig("invalid whiteboard image endpoint".into()))?;
        if let Some(tier) = match size {
            BoardImageSize::Card => Some("card"),
            BoardImageSize::Screen => Some("screen"),
            BoardImageSize::Original => None,
        } {
            url.query_pairs_mut().append_pair("size", tier);
        }
        let token = self.tokens.access_token().await?;
        let send = |token: String| self.http.get(url.clone()).bearer_auth(token).send();
        let network =
            |_: reqwest::Error| DomainError::Network("whiteboard image request failed".into());
        let mut response = send(token.clone()).await.map_err(network)?;
        if response.status() == StatusCode::UNAUTHORIZED {
            response = send(self.tokens.refresh_rejected(&token).await?)
                .await
                .map_err(network)?;
        }
        if response.url().origin() != url.origin() {
            return Err(DomainError::Protocol(
                "whiteboard image redirected to a different origin".into(),
            ));
        }
        match response.status() {
            StatusCode::OK => {
                let content_type = response
                    .headers()
                    .get(reqwest::header::CONTENT_TYPE)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or_default();
                let mime = content_type
                    .split(';')
                    .next()
                    .unwrap_or_default()
                    .trim()
                    .to_ascii_lowercase();
                if !mime.starts_with("image/") {
                    return Err(DomainError::Protocol(
                        "whiteboard asset is not an image".into(),
                    ));
                }
                Ok((mime, response.bytes().await.map_err(network)?.to_vec()))
            }
            StatusCode::UNAUTHORIZED => Err(DomainError::Unauthenticated(
                "whiteboard image authorization failed".into(),
            )),
            StatusCode::FORBIDDEN => Err(DomainError::Forbidden(
                "whiteboard image access denied".into(),
            )),
            StatusCode::NOT_FOUND => Err(DomainError::NotFound(
                "whiteboard image is unavailable".into(),
            )),
            StatusCode::TOO_MANY_REQUESTS | StatusCode::SERVICE_UNAVAILABLE => Err(
                DomainError::Unavailable("whiteboard image service is busy".into()),
            ),
            _ => Err(DomainError::Network(
                "whiteboard image service returned an error".into(),
            )),
        }
    }
}
