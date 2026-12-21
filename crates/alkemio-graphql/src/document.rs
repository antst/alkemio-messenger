// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::{
    DocumentCan, DocumentCard, DocumentId, DocumentInfo, DocumentKind, DocumentRef, DomainError,
    DomainResult, resolve_same_origin_url,
};
use reqwest::StatusCode;
use serde::Deserialize;
use serde_json::json;

use crate::AlkemioGraphqlClient;

const DOCUMENT_FIELDS: &str = "
fragment NativeDocument on Document {
    id url docType engine updatedAt draftExpiresAt
    about { displayName }
    preview { url }
    can { read edit rename delete share sign }
}
";

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct About {
    display_name: String,
}

#[derive(Deserialize)]
struct Preview {
    url: Option<String>,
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
    updated_at: String,
    draft_expires_at: Option<String>,
    can: DocumentCan,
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
                    resolve.space.map(|space| space.about.display_name),
                )
            }
        };
        Ok(doc.and_then(|doc| {
            let kind = match (doc.engine.as_str(), doc.doc_type.as_str()) {
                ("yjs", "RICHTEXT") => DocumentKind::Memo,
                ("yjs", "EXCALIDRAW") => DocumentKind::Whiteboard,
                _ => return None,
            };
            doc.can.read.then(|| DocumentInfo {
                card: DocumentCard {
                    id: doc.id,
                    kind,
                    title: doc
                        .about
                        .map(|about| about.display_name)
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
            StatusCode::UNPROCESSABLE_ENTITY => Err(DomainError::MemoPdfTooLarge),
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
