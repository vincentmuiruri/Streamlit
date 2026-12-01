import streamlit as st
import joblib
import numpy as np

# Load the Pretrained Model
@st.cache_resource
def load_model():
    return joblib.load('pretrained_model.pkl')

# Streamlit App
st.title("Room Price Prediction App")
st.write("This app predicts the price of a room based on user inputs.")

# Load the model
model = load_model()

# User Inputs
st.header("Enter Room Details")
minimum_nights = st.number_input("Minimum Nights", min_value=1, max_value=100, value=1)
number_of_reviews = st.number_input("Number of Reviews", min_value=0, value=0)
reviews_per_month = st.number_input("Reviews Per Month", min_value=0.0, step=0.1, value=0.0)
calculated_host_listings_count = st.number_input("Host Listings Count", min_value=1, value=1)
availability_365 = st.number_input("Availability in 365 Days", min_value=0, max_value=365, value=0)

# Predict Price
if st.button("Predict Price"):
    input_data = np.array([[minimum_nights, number_of_reviews, reviews_per_month,
                            calculated_host_listings_count, availability_365]])
    prediction = model.predict(input_data)
    st.subheader(f"Predicted Price: ${prediction[0]:.2f}")
