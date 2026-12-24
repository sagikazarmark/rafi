// Dioxus 0.7's Routable emits error handling for infallible String segments.
// The generated impl is outside the enum, so scope the lint to this module.
#![allow(unreachable_code)]

use dioxus::prelude::*;

use super::admin::{AdminHome, RaffleAdmin};
use super::fairness::Fairness;
use super::screen::Screen;
use super::verify::Verify;
use super::{AdminLayout, Home, NotFound};

#[derive(Debug, Clone, Routable, PartialEq)]
#[rustfmt::skip]
pub enum Route {
    #[route("/")]
    Home {},
    #[nest("/admin")]
        #[layout(AdminLayout)]
            #[route("/")]
            AdminHome {},
            // The tab in the URL (`?tab=people`): a reload mid-evening comes
            // back to it.
            #[route("/r/:id?:tab")]
            RaffleAdmin { id: String, tab: Option<String> },
        #[end_layout]
    #[end_nest]
    #[route("/s/:slug")]
    Screen { slug: String },
    #[route("/v/:slug")]
    Verify { slug: String },
    #[route("/fairness")]
    Fairness {},
    #[route("/:..segments")]
    NotFound { segments: Vec<String> },
}
